import Foundation
import AVFoundation

/// 海角 HLS 真 key 还原：
/// m3u8 里 EXT-X-KEY 指向的 16 字节是假 key；把 m3u8 后缀换成 .jpg
/// 取到的 base64 文本解码为 pad，real_key[i] = 假key[i] XOR pad[i % pad.count]。
///
/// 实现方式：用自定义 scheme 包装播放列表，ResourceLoader 拦截播放列表
/// 请求并改写其中的 key URI 为自定义 scheme；key 请求被拦截后现场
/// 计算真 key 返回。分片 URI 改写为绝对 https 地址由 AVPlayer 直连 CDN。
final class HLSKeyLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let playlistScheme = "hjhls"
    static let keyScheme = "hjkey"

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg)
    }()

    /// 直接可播的媒体容器后缀：这些走原生直连，不包装成 HLS。
    private static let directMediaExtensions: Set<String> = ["mp4", "mov", "m4v", "m4a", "mp3"]

    /// 为 HLS 播放列表创建带真 key 还原的 AVURLAsset；
    /// 直接媒体文件（mp4/mov/…）返回 nil，交给 AVPlayer 直连。
    /// 不强制要求 `.m3u8` 后缀：海角视频接口偶尔返回无后缀的播放列表地址。
    static func makeAsset(for url: URL) -> (asset: AVURLAsset, loader: HLSKeyLoader)? {
        guard !Self.directMediaExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        var comps = URLComponents()
        comps.scheme = playlistScheme
        comps.host = "playlist"
        comps.queryItems = [URLQueryItem(name: "u", value: url.absoluteString)]
        guard let wrapped = comps.url else { return nil }
        let loader = HLSKeyLoader()
        let asset = AVURLAsset(url: wrapped)
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "hj.hls.keyloader"))
        return (asset, loader)
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = loadingRequest.request.url else { return false }
        switch url.scheme {
        case Self.playlistScheme:
            Task { await handlePlaylist(loadingRequest, wrappedURL: url) }
            return true
        case Self.keyScheme:
            Task { await handleKey(loadingRequest, wrappedURL: url) }
            return true
        default:
            return false
        }
    }

    // MARK: - Playlist

    private func handlePlaylist(_ request: AVAssetResourceLoadingRequest, wrappedURL: URL) async {
        guard let original = Self.queryValue("u", in: wrappedURL).flatMap(URL.init(string:)) else {
            request.finishLoading(with: URLError(.badURL)); return
        }
        do {
            let (data, _) = try await fetch(original)
            guard let text = String(data: data, encoding: .utf8) else {
                request.finishLoading(with: URLError(.cannotDecodeContentData)); return
            }
            let rewritten = Self.rewritePlaylist(text, playlistURL: original)
            respond(request, data: Data(rewritten.utf8),
                    contentType: "application/vnd.apple.mpegurl")
        } catch {
            request.finishLoading(with: error)
        }
    }

    /// 把子播放列表 URL 包成 hjhls scheme，交给 ResourceLoader 再拦截。
    private static func wrapPlaylist(_ absolute: URL) -> String {
        var comps = URLComponents()
        comps.scheme = playlistScheme
        comps.host = "playlist"
        comps.queryItems = [URLQueryItem(name: "u", value: absolute.absoluteString)]
        return comps.url?.absoluteString ?? absolute.absoluteString
    }

    /// 改写播放列表：key URI -> hjkey scheme；子播放列表 -> hjhls scheme；
    /// 其余相对 URI（分片等）-> 绝对 https 地址。
    static func rewritePlaylist(_ text: String, playlistURL: URL) -> String {
        func rewriteURIAttribute(in line: String, transform: (URL) -> String) -> String? {
            guard let re = try? NSRegularExpression(pattern: #"URI="([^"]+)""#),
                  let match = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let full = Range(match.range, in: line),
                  let valueRange = Range(match.range(at: 1), in: line),
                  let absolute = URL(string: String(line[valueRange]), relativeTo: playlistURL)?.absoluteURL
            else { return nil }
            return line.replacingCharacters(in: full, with: "URI=\"\(transform(absolute))\"")
        }
        // #EXT-X-STREAM-INF 下一行必然是变体播放列表（哪怕没有 .m3u8 后缀）
        var nextLineIsPlaylist = false
        return text.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#EXT-X-STREAM-INF") {
                nextLineIsPlaylist = true
                return line
            }
            if trimmed.hasPrefix("#EXT-X-KEY") {
                nextLineIsPlaylist = false
                return rewriteURIAttribute(in: line) { keyURL in
                    var comps = URLComponents()
                    comps.scheme = keyScheme
                    comps.host = "key"
                    comps.queryItems = [
                        URLQueryItem(name: "k", value: keyURL.absoluteString),
                        URLQueryItem(name: "p", value: playlistURL.absoluteString),
                    ]
                    return comps.url?.absoluteString ?? keyURL.absoluteString
                } ?? line
            }
            if trimmed.hasPrefix("#") {
                nextLineIsPlaylist = false
                // EXT-X-MEDIA / EXT-X-I-FRAME-STREAM-INF / EXT-X-MAP 等带 URI 属性的行：
                // 指向播放列表的包成 hjhls，其余绝对化。
                return rewriteURIAttribute(in: line) { uri in
                    let ext = uri.pathExtension.lowercased()
                    if ext == "m3u8" || (ext.isEmpty && trimmed.hasPrefix("#EXT-X-MEDIA")) {
                        return Self.wrapPlaylist(uri)
                    }
                    return uri.absoluteString
                } ?? line
            }
            if trimmed.isEmpty { return line }
            guard let absolute = URL(string: trimmed, relativeTo: playlistURL)?.absoluteURL else {
                nextLineIsPlaylist = false
                return line
            }
            let isPlaylist = nextLineIsPlaylist || absolute.pathExtension.lowercased() == "m3u8"
            nextLineIsPlaylist = false
            return isPlaylist ? Self.wrapPlaylist(absolute) : absolute.absoluteString
        }.joined(separator: "\n")
    }

    // MARK: - Key

    private func handleKey(_ request: AVAssetResourceLoadingRequest, wrappedURL: URL) async {
        guard let keyURL = Self.queryValue("k", in: wrappedURL).flatMap(URL.init(string:)),
              let playlistURL = Self.queryValue("p", in: wrappedURL).flatMap(URL.init(string:)) else {
            request.finishLoading(with: URLError(.badURL)); return
        }
        do {
            let (fakeKey, _) = try await fetch(keyURL)
            let realKey = await Self.realKey(fakeKey: fakeKey, playlistURL: playlistURL, fetch: fetch)
            respond(request, data: realKey, contentType: "application/octet-stream")
        } catch {
            request.finishLoading(with: error)
        }
    }

    /// 真 key = 假 key 与同名 .jpg 的 base64 pad 循环 XOR。
    /// pad 拉取/解码失败时原样返回假 key（兼容未混淆的流）。
    static func realKey(fakeKey: Data, playlistURL: URL,
                        fetch: (URL) async throws -> (Data, URLResponse)) async -> Data {
        let padURL = playlistURL.deletingPathExtension().appendingPathExtension("jpg")
        guard let (padData, _) = try? await fetch(padURL),
              let padText = String(data: padData, encoding: .utf8),
              let pad = Data(base64Encoded: padText.trimmingCharacters(in: .whitespacesAndNewlines),
                             options: .ignoreUnknownCharacters),
              !pad.isEmpty else {
            return fakeKey
        }
        return Data(fakeKey.enumerated().map { index, byte in byte ^ pad[index % pad.count] })
    }

    // MARK: - Helpers

    private func fetch(_ url: URL) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.setValue(API.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(API.base + "/", forHTTPHeaderField: "Referer")
        return try await session.data(for: req)
    }

    private func respond(_ request: AVAssetResourceLoadingRequest, data: Data, contentType: String) {
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = false
        }
        if let dataRequest = request.dataRequest {
            let offset = Int(dataRequest.requestedOffset)
            if offset < data.count {
                // 注意：isByteRangeAccessSupported = false 时，AVFoundation 即使先发一个
                // requestedLength=2 的探测请求，也期望拿到整份数据；若按 requestedLength
                // 截断会报 "Cannot Open"（-11828/-12847）。所以这里一律返回剩余全部字节。
                dataRequest.respond(with: data.subdata(in: offset..<data.count))
            }
        }
        request.finishLoading()
    }

    private static func queryValue(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value
    }
}
