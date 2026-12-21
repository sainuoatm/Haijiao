import Foundation
import Combine
import CryptoKit
import Security

// MARK: - Keychain

enum Keychain {
    static func set(_ value: String?, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Session

final class Session: ObservableObject {
    static let shared = Session()
    @Published var token: String? = Keychain.get("token")
    @Published var userId: String? = Keychain.get("userId")
    @Published var username: String? = Keychain.get("username")
    var isLoggedIn: Bool { token != nil && userId != nil }

    func save(token: String, userId: String, username: String) {
        self.token = token; self.userId = userId; self.username = username
        Keychain.set(token, for: "token")
        Keychain.set(userId, for: "userId")
        Keychain.set(username, for: "username")
    }
    func logout() {
        token = nil; userId = nil; username = nil
        Keychain.set(nil, for: "token")
        Keychain.set(nil, for: "userId")
        Keychain.set(nil, for: "username")
        Keychain.set(nil, for: "password")
    }
}

// MARK: - Dynamic JSON helpers

typealias JSON = [String: Any]

func jInt(_ v: Any?) -> Int {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) ?? 0 }
    return 0
}
func jStr(_ v: Any?) -> String {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
}
func jBool(_ v: Any?) -> Bool {
    if let b = v as? Bool { return b }
    if let n = v as? NSNumber { return n.boolValue }
    return false
}

// MARK: - Models

struct Attachment: Identifiable {
    let id: Int
    let category: String
    let remoteUrl: String
    init(_ d: JSON) {
        id = jInt(d["id"])
        category = jStr(d["category"])
        remoteUrl = jStr(d["remoteUrl"])
    }
}

struct Door: Identifiable {
    let id: Int
    let title: String
    let description: String
    let imgUrl: String
    let viewCount: Int
    let commentCount: Int
    init(_ d: JSON) {
        id = jInt(d["id"])
        title = jStr(d["title"])
        description = jStr(d["description"])
        imgUrl = jStr(d["img_url"])
        viewCount = jInt(d["view_count"])
        commentCount = jInt(d["comment_count"])
    }
}

struct Topic: Identifiable {
    let topicId: Int
    var id: Int { topicId }
    let title: String
    let userId: Int
    let nickname: String
    let createTime: String
    let viewCount: Int
    let commentCount: Int
    let likeCount: Int
    let hasVideo: Bool
    let hasPic: Bool
    let content: String
    let attachments: [Attachment]
    let doors: [Door]
    let folderId: String

    init(_ d: JSON) {
        topicId = jInt(d["topicId"] ?? d["id"])
        title = jStr(d["title"])
        let user = d["user"] as? JSON ?? [:]
        userId = jInt(user["id"] ?? d["userId"])
        nickname = jStr(user["nickname"] ?? d["nickname"])
        createTime = jStr(d["createTime"])
        viewCount = jInt(d["viewCount"] ?? d["view_count"])
        commentCount = jInt(d["commentCount"] ?? d["comment_count"])
        likeCount = jInt(d["likeCount"] ?? d["like_count"])
        hasVideo = jBool(d["hasVideo"])
        hasPic = jBool(d["hasPic"])
        content = jStr(d["content"])
        attachments = (d["attachments"] as? [JSON] ?? []).map(Attachment.init)
        doors = (d["doors"] as? [JSON] ?? []).map(Door.init)
        folderId = jStr(d["folderId"])
    }
    init(topicId: Int, title: String) {
        self.init(["topicId": topicId, "title": title])
    }
    var coverRemoteUrl: String? {
        attachments.first { $0.category == "images" && !$0.remoteUrl.isEmpty }?.remoteUrl
    }
}

struct FollowingUser: Identifiable {
    let userId: Int
    var id: Int { userId }
    let nickname: String
    let fansCount: Int
    let description: String
    let vip: Int
    init(_ d: JSON) {
        userId = jInt(d["userId"] ?? d["id"])
        nickname = jStr(d["nickname"])
        fansCount = jInt(d["fansCount"])
        description = jStr(d["description"])
        vip = jInt(d["vip"])
    }
}

struct PageResult<T> {
    let items: [T]
    let hasMore: Bool
}

// MARK: - API client (ported from JSBox scripts/api)

enum APIError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

enum API {
    static let base = "https://haijiao.com"
    static let version = "211112203214"
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    static func tripleBase64Decode(_ s: String) throws -> Any {
        var cur = s
        for _ in 0..<3 {
            guard let data = Data(base64Encoded: cur),
                  let str = String(data: data, encoding: .utf8) else {
                throw APIError.message("响应数据解码失败")
            }
            cur = str
        }
        guard let data = cur.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            throw APIError.message("响应数据解码失败")
        }
        return obj
    }

    private static func request(path: String, method: String = "GET",
                                jsonBody: JSON? = nil, formBody: String? = nil,
                                auth: Bool = true) async throws -> Any {
        guard let url = URL(string: base + path) else { throw APIError.message("URL 无效") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "accept")
        req.setValue(version, forHTTPHeaderField: "mver")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let s = Session.shared
        req.setValue(auth ? (s.userId ?? "null") : "null", forHTTPHeaderField: "x-user-id")
        req.setValue(auth ? (s.token ?? "null") : "null", forHTTPHeaderField: "x-user-token")
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        } else if let formBody {
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "content-type")
            req.httpBody = formBody.data(using: .utf8)
        }
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            throw APIError.message("服务器返回异常")
        }
        let ok = jBool(obj["success"]) || jInt(obj["errorCode"]) == 0 && obj["data"] != nil
        guard ok else {
            throw APIError.message(jStr(obj["message"]).isEmpty ? "请求失败" : jStr(obj["message"]))
        }
        if let payload = obj["data"] as? String, !payload.isEmpty {
            return try tripleBase64Decode(payload)
        }
        return obj
    }

    private static func parsePage<T>(_ obj: Any, _ map: (JSON) -> T) -> PageResult<T> {
        guard let d = obj as? JSON else { return PageResult(items: [], hasMore: false) }
        let results = (d["results"] as? [JSON] ?? []).map(map)
        var hasMore = false
        if let p = d["page"] as? JSON {
            hasMore = jInt(p["page"]) * jInt(p["limit"]) < jInt(p["total"])
        }
        return PageResult(items: results, hasMore: hasMore)
    }

    static func login(username: String, password: String) async throws {
        let sign = Insecure.MD5.hash(data: Data((username + password + userAgent).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let obj = try await request(path: "/api/login/signin", method: "POST", jsonBody: [
            "username": username, "password": password, "sign": sign,
            "captchaCode": "", "captchaId": "", "ref": "/"
        ], auth: false)
        guard let d = obj as? JSON, let token = d["token"] as? String else {
            throw APIError.message("登录失败")
        }
        let user = d["user"] as? JSON ?? [:]
        await MainActor.run {
            Session.shared.save(token: token, userId: jStr(user["id"]), username: jStr(user["username"]))
            Keychain.set(password, for: "password")
            Keychain.set(username, for: "loginUsername")
        }
    }

    static func hotTopics(page: Int) async throws -> PageResult<Topic> {
        parsePage(try await request(path: "/api/topic/hot/topics?page=\(page)"), Topic.init)
    }


    // 新闻/最新（接口来自公开客户端实现，未真机验证）
    static func newsTopics(page: Int) async throws -> PageResult<Topic> {
        parsePage(try await request(path: "/api/topic/node/news?page=\(page)&limit=20"), Topic.init)
    }

    static func nodeTopics(nodeId: Int, type: Int = 2, page: Int) async throws -> PageResult<Topic> {
        parsePage(try await request(path: "/api/topic/node/topics?nodeId=\(nodeId)&type=\(type)&page=\(page)&limit=20"), Topic.init)
    }

    private static var nodeCache: [(id: Int, name: String)]?
    // 节点列表 /api/topic/nodes_by_ver/v2，按名称找原创/推荐节点 id（未真机验证）
    static func nodeId(named keyword: String) async throws -> Int? {
        if nodeCache == nil {
            let obj = try await request(path: "/api/topic/nodes_by_ver/v2?ver=0")
            var found: [(Int, String)] = []
            func walk(_ v: Any) {
                if let d = v as? JSON {
                    let name = jStr(d["name"].flatMap { $0 } ?? d["title"] ?? "")
                    let id = Int(jStr(d["id"] ?? d["nodeId"] ?? "")) ?? 0
                    if id > 0 && !name.isEmpty { found.append((id, name)) }
                    d.values.forEach(walk)
                } else if let a = v as? [Any] { a.forEach(walk) }
            }
            walk(obj)
            nodeCache = found
        }
        return nodeCache?.first { $0.name.contains(keyword) }?.id
    }

    // 原创：节点名含「原创」；找不到退回全部节点最新
    static func originalTopics(page: Int) async throws -> PageResult<Topic> {
        if let id = try await nodeId(named: "原创") {
            return try await nodeTopics(nodeId: id, page: page)
        }
        return try await nodeTopics(nodeId: 0, type: 1, page: page)
    }

    // 推荐：节点名含「推荐」；找不到退回热帖
    static func recommendTopics(page: Int) async throws -> PageResult<Topic> {
        if let id = try await nodeId(named: "推荐") {
            return try await nodeTopics(nodeId: id, page: page)
        }
        return try await hotTopics(page: page)
    }

    static func topicDetail(_ id: Int) async throws -> Topic {
        let obj = try await request(path: "/api/topic/\(id)")
        guard let d = obj as? JSON else { throw APIError.message("获取帖子详情失败") }
        return Topic(d)
    }

    static func videoUrl(videoId: Int, resourceId: Int) async throws -> String {
        let obj = try await request(path: "/api/attachment", method: "POST", jsonBody: [
            "id": videoId, "resource_type": "topic", "resource_id": resourceId, "line": "vip"
        ])
        guard let d = obj as? JSON else { throw APIError.message("获取视频链接失败") }
        let url = jStr(d["remoteUrl"])
        if url.isEmpty { throw APIError.message("无法获取视频链接") }
        return url
    }

    static func userTopics(userId: Int, type: Int, page: Int) async throws -> PageResult<Topic> {
        parsePage(try await request(path: "/api/topic/node/topics?page=\(page)&userId=\(userId)&type=\(type)"), Topic.init)
    }

    static func search(key: String, page: Int) async throws -> [Topic] {
        let body = "key=\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key)&node_id=0&page=\(page)"
        let obj = try await request(path: "/api/topic/search", method: "POST", formBody: body)
        if let arr = obj as? [JSON] { return arr.map(Topic.init) }
        return parsePage(obj, Topic.init).items
    }

    static func followingUsers(page: Int, nickname: String = "") async throws -> PageResult<FollowingUser> {
        let q = nickname.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return parsePage(try await request(path: "/api/user/favorite/usersV2?page=\(page)&limit=20&nickname=\(q)"), FollowingUser.init)
    }

    static func favoriteTopics(folderId: String, page: Int) async throws -> PageResult<Topic> {
        parsePage(try await request(path: "/api/favorite/v2/topics?folderId=\(folderId)&page=\(page)&limit=20"), Topic.init)
    }

    static func addFavorite(topicId: Int, folderId: String) async throws {
        _ = try await request(path: "/api/favorite/v2/add?entityType=topic&entityId=\(topicId)&folderId=\(folderId)")
    }

    static func removeFavorite(topicId: Int) async throws {
        _ = try await request(path: "/api/favorite/v2/delete?entityIds=\(topicId)&entityType=topic")
    }

    // MARK: Follow user (真实接口,依据公开客户端 upkm/haijiao request.ts addFollow/cancelFollow/checkFollow)
    static func followUser(userId: Int) async throws {
        _ = try await request(path: "/api/user/favorite?targetId=\(userId)&opt=add")
    }

    static func unfollowUser(userId: Int) async throws {
        _ = try await request(path: "/api/user/favorite?targetId=\(userId)&opt=rm")
    }

    /// 是否已关注:先按昵称搜关注列表,未命中再翻页扫描(上限 5 页)
    static func isFollowing(userId: Int, nickname: String) async throws -> Bool {
        if let info = try? await request(path: "/api/user/info/\(userId)") as? JSON,
           let v = info["isFavorite"] {
            if let b = v as? Bool { return b }
            if let n = v as? NSNumber { return n.boolValue }
        }
        if !nickname.isEmpty {
            let r = try await followingUsers(page: 1, nickname: nickname)
            if r.items.contains(where: { $0.userId == userId }) { return true }
        }
        var page = 1
        while page <= 5 {
            let r = try await followingUsers(page: page)
            if r.items.contains(where: { $0.userId == userId }) { return true }
            if !r.hasMore { break }
            page += 1
        }
        return false
    }
}

// MARK: - Image URL decode (ported from scripts/utils/imgDecode.js)

enum ImgDecode {
    private static let keyStr = Array("ABCD*EFGHIJKLMNOPQRSTUVWX#YZabcdefghijklmnopqrstuvwxyz1234567890")

    static func decodeCustomBase64(_ encoded: String) -> String {
        let cleaned = encoded.filter { $0.isLetter || $0.isNumber || $0 == "*" || $0 == "#" }
        let chars = Array(cleaned)
        var bytes: [UInt8] = []
        var i = 0
        func idx(_ c: Character?) -> Int {
            guard let c, let p = keyStr.firstIndex(of: c) else { return 64 }
            return p
        }
        while i < chars.count {
            let e1 = idx(chars[i]); i += 1
            let e2 = idx(i < chars.count ? chars[i] : nil); i += 1
            let e3 = idx(i < chars.count ? chars[i] : nil); i += 1
            let e4 = idx(i < chars.count ? chars[i] : nil); i += 1
            bytes.append(UInt8(truncatingIfNeeded: (e1 << 2) | (e2 >> 4)))
            if e3 != 64 { bytes.append(UInt8(truncatingIfNeeded: ((e2 & 15) << 4) | (e3 >> 2))) }
            if e4 != 64 { bytes.append(UInt8(truncatingIfNeeded: ((e3 & 3) << 6) | e4)) }
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static var cache: [String: String] = [:]

    static func realUrl(for remoteUrl: String) async -> String? {
        if !remoteUrl.hasSuffix(".txt") { return remoteUrl }
        if let hit = cache[remoteUrl] { return hit }
        guard let url = URL(string: remoteUrl),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var real = decodeCustomBase64(text.trimmingCharacters(in: .whitespacesAndNewlines))
        real = real.filter { !$0.isASCII || ($0.asciiValue ?? 0) > 31 }
        while let last = real.last, !"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/.-_:?=&%+".contains(last) {
            real.removeLast()
        }
        if !real.isEmpty { cache[remoteUrl] = real }
        return real.isEmpty ? nil : real
    }
}

func formatCount(_ n: Int) -> String {
    if n >= 10000 { return String(format: "%.1fw", Double(n) / 10000) }
    if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
    return "\(n)"
}
