import UIKit
import ImageIO
import CryptoKit

/// 图片管线：内存缓存 + 磁盘缓存 + 后台降采样解码 + 并发去重/限流。
/// 列表缩略图与详情大图用不同 maxPixel，缓存 key 含尺寸档位，互不污染。
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let memory = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let diskDir: URL

    init() {
        memory.countLimit = 300
        memory.totalCostLimit = 150 * 1024 * 1024
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.urlCache = URLCache(memoryCapacity: 20 * 1024 * 1024,
                                 diskCapacity: 200 * 1024 * 1024)
        cfg.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: cfg)
        diskDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    private func key(_ url: String, _ maxPixel: Int) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + "_\(maxPixel)"
    }

    func image(remoteUrl: String, maxPixel: Int) async -> UIImage? {
        guard let real = await ImgDecode.realUrl(for: remoteUrl) else { return nil }
        let k = key(real, maxPixel)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        if let task = inflight[k] { return await task.value }
        let task = Task<UIImage?, Never> { [self] in
            await load(real: real, key: k, maxPixel: maxPixel)
        }
        inflight[k] = task
        let result = await task.value
        inflight[k] = nil
        return result
    }

    /// 预加载（相邻图/详情前几张），不阻塞 UI。
    func prefetch(remoteUrls: [String], maxPixel: Int) {
        for u in remoteUrls {
            Task(priority: .utility) { _ = await image(remoteUrl: u, maxPixel: maxPixel) }
        }
    }

    private func load(real: String, key k: String, maxPixel: Int) async -> UIImage? {
        let file = diskDir.appendingPathComponent(k)
        // 磁盘缓存命中：后台降采样解码
        if let data = try? Data(contentsOf: file),
           let img = await decode(data: data, maxPixel: maxPixel) {
            store(img, key: k)
            return img
        }
        guard let url = URL(string: real),
              let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true,
              !data.isEmpty else { return nil }
        try? data.write(to: file, options: .atomic)
        guard let img = await decode(data: data, maxPixel: maxPixel) else { return nil }
        store(img, key: k)
        return img
    }

    private func store(_ img: UIImage, key k: String) {
        let cost = Int(img.size.width * img.size.height * 4)
        memory.setObject(img, forKey: k as NSString, cost: cost)
    }

    /// ImageIO 降采样：只解码到显示尺寸，避免大图全尺寸解码卡顿/爆内存。
    private func decode(data: Data, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) else {
                return UIImage(data: data)
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
                return UIImage(data: data)
            }
            return UIImage(cgImage: cg)
        }.value
    }
}
