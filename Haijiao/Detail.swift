import SwiftUI
import AVKit

enum ContentBlock: Identifiable {
    case text(String)
    case image(String)
    case door(Int)
    case sell
    var id: String {
        switch self {
        case .text(let t): return "t" + t
        case .image(let u): return "i" + u
        case .door(let d): return "d\(d)"
        case .sell: return "sell"
        }
    }
}

func parseContent(_ html: String) -> [ContentBlock] {
    var decoded = html
    // unicode escapes
    if let re = try? NSRegularExpression(pattern: #"\\u([0-9a-fA-F]{4})"#) {
        var result = ""
        var last = decoded.startIndex
        for m in re.matches(in: decoded, range: NSRange(decoded.startIndex..., in: decoded)) {
            guard let r = Range(m.range, in: decoded), let hr = Range(m.range(at: 1), in: decoded) else { continue }
            result += decoded[last..<r.lowerBound]
            if let code = UInt32(decoded[hr], radix: 16), let scalar = Unicode.Scalar(code) {
                result.append(Character(scalar))
            }
            last = r.upperBound
        }
        result += decoded[last...]
        decoded = result
    }
    var blocks: [ContentBlock] = []
    let parts = decoded
        .replacingOccurrences(of: "</p>", with: "\n")
        .replacingOccurrences(of: "<p>", with: "\n")
        .components(separatedBy: "\n")
    let imgRe = try? NSRegularExpression(pattern: #"<img[^>]*src="([^"]+)"[^>]*/?>"#, options: .caseInsensitive)
    let doorRe = try? NSRegularExpression(pattern: #"\[door\](\d+)\[/door\]"#)
    for para in parts {
        let p = para.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { continue }
        var found = false
        if let imgRe {
            for m in imgRe.matches(in: p, range: NSRange(p.startIndex..., in: p)) {
                if let r = Range(m.range(at: 1), in: p) {
                    blocks.append(.image(String(p[r]))); found = true
                }
            }
        }
        if let doorRe {
            for m in doorRe.matches(in: p, range: NSRange(p.startIndex..., in: p)) {
                if let r = Range(m.range(at: 1), in: p), let id = Int(p[r]) {
                    blocks.append(.door(id)); found = true
                }
            }
        }
        if p.contains("sell-btn") || p.contains("sell_line") {
            blocks.append(.sell); continue
        }
        var text = p
        text = text.replacingOccurrences(of: #"<img[^>]*/?>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[door\]\d+\[/door\]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { blocks.append(.text(text)) }
        _ = found
    }
    return blocks
}

struct TopicDetailView: View {
    let topicId: Int
    @State private var topic: Topic?
    @State private var error: String?
    @State private var favorited = false
    @State private var message: String?
    @State private var gallery: [String] = []
    @State private var galleryIndex = 0
    @State private var showGallery = false
    @State private var player: AVPlayer?
    @State private var keyLoader: HLSKeyLoader?
    @AppStorage("folderId") private var folderId = ""
    @AppStorage("pids") private var pids = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let topic {
                    Text(topic.title).font(.title3).bold()
                    if topic.userId != 0 {
                        NavigationLink(value: UserRef(id: topic.userId, nickname: topic.nickname)) {
                            Text("\(topic.nickname) · \(topic.createTime)")
                                .font(.subheadline).foregroundStyle(Color.accentColor)
                        }
                    }
                    Text("👁 \(topic.viewCount)  💬 \(topic.commentCount)  ❤️ \(topic.likeCount)")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    ForEach(parseContent(topic.content)) { block in
                        blockView(block, topic: topic)
                    }
                    ForEach(topic.attachments.filter { $0.category == "video" }) { video in
                        Button {
                            Task { await play(video: video, topic: topic) }
                        } label: {
                            Label("播放视频", systemImage: "play.circle.fill")
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(Color.black.opacity(0.85))
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    if let message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let error {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding()
        }
        .navigationTitle("帖子详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Image(systemName: favorited ? "star.fill" : "star")
                }
                if let url = URL(string: "https://haijiao.com/post/details?pid=\(topicId)") {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .task { await load() }
        .fullScreenCover(isPresented: $showGallery) {
            GalleryView(urls: gallery, index: galleryIndex)
        }
        .sheet(item: Binding(get: { player.map { PlayerBox(player: $0) } },
                             set: { if $0 == nil { player = nil } })) { box in
            VideoPlayer(player: box.player).ignoresSafeArea()
                .onAppear { box.player.play() }
        }
    }

    @ViewBuilder
    private func blockView(_ block: ContentBlock, topic: Topic) -> some View {
        switch block {
        case .text(let t):
            Text(t).font(.body).textSelection(.enabled)
        case .image(let url):
            DecodedImage(remoteUrl: url, contentMode: .fit, maxPixel: 1200)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onTapGesture {
                    let imgs = parseContent(topic.content).compactMap {
                        if case .image(let u) = $0 { return u } else { return nil }
                    }
                    gallery = imgs
                    galleryIndex = imgs.firstIndex(of: url) ?? 0
                    showGallery = true
                }
        case .door(let id):
            if let door = topic.doors.first(where: { $0.id == id }) {
                NavigationLink(value: door.id) {
                    HStack(spacing: 10) {
                        DecodedImage(remoteUrl: door.imgUrl.isEmpty ? nil : door.imgUrl, maxPixel: 300)
                            .frame(width: 100, height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(door.title).font(.subheadline).bold().lineLimit(2)
                                .foregroundStyle(.primary)
                            Text(door.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("👁 \(door.viewCount)  💬 \(door.commentCount)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(Color.gray.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            } else {
                NavigationLink(value: id) {
                    Text("📎 查看帖子 #\(id)").frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        case .sell:
            Text("💰 内容需购买后查看").bold().foregroundStyle(.orange)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func load() async {
        do {
            let t = try await API.topicDetail(topicId)
            topic = t
            favorited = !t.folderId.isEmpty
            let imgs = parseContent(t.content).compactMap {
                if case .image(let u) = $0 { return u } else { return nil }
            }
            await ImagePipeline.shared.prefetch(remoteUrls: Array(imgs.prefix(6)), maxPixel: 1200)
            error = nil
        } catch {
            self.error = "加载失败: \(error.localizedDescription)"
        }
    }

    private func toggleFavorite() async {
        do {
            if favorited {
                try await API.removeFavorite(topicId: topicId)
                favorited = false; message = "已取消收藏"
            } else {
                guard !folderId.isEmpty else { message = "请先在设置中配置收藏夹 ID"; return }
                try await API.addFavorite(topicId: topicId, folderId: folderId)
                favorited = true; message = "收藏成功"
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func play(video: Attachment, topic: Topic) async {
        let pidList = pids.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let resourceId = pidList.randomElement() ?? topic.topicId
        do {
            let urlStr = try await API.videoUrl(videoId: video.id, resourceId: resourceId)
            guard let url = URL(string: urlStr) else { message = "视频链接无效"; return }
            if let (asset, loader) = HLSKeyLoader.makeAsset(for: url) {
                // 加密 HLS：拦截 key 请求还原真 key（见 HLSKeyLoader）
                keyLoader = loader
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            } else {
                keyLoader = nil
                player = AVPlayer(url: url)
            }
        } catch {
            message = "获取视频失败: \(error.localizedDescription)"
        }
    }
}

struct PlayerBox: Identifiable {
    let id = UUID()
    let player: AVPlayer
}

struct GalleryView: View {
    let urls: [String]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(urls.indices, id: \.self) { i in
                    DecodedImage(remoteUrl: urls[i], contentMode: .fit, maxPixel: 2048).tag(i)
                }
            }
            .tabViewStyle(.page)
            .onChange(of: index) { _, i in
                let near = [i - 1, i + 1].filter { urls.indices.contains($0) }.map { urls[$0] }
                Task { await ImagePipeline.shared.prefetch(remoteUrls: near, maxPixel: 2048) }
            }
            .task {
                let near = [index - 1, index + 1].filter { urls.indices.contains($0) }.map { urls[$0] }
                await ImagePipeline.shared.prefetch(remoteUrls: near, maxPixel: 2048)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title).foregroundStyle(.white.opacity(0.8))
                    }
                }
                Spacer()
                Text("\(index + 1) / \(urls.count)").foregroundStyle(.white)
            }
            .padding()
        }
    }
}
