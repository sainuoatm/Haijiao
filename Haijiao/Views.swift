import SwiftUI
import AVKit

// MARK: - Decoded remote image

struct DecodedImage: View {
    let remoteUrl: String?
    var contentMode: ContentMode = .fill
    @State private var realUrl: String?

    var body: some View {
        Group {
            if let realUrl, let url = URL(string: realUrl) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: contentMode)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .task(id: remoteUrl) {
            guard let remoteUrl else { return }
            realUrl = await ImgDecode.realUrl(for: remoteUrl)
        }
    }
    private var placeholder: some View {
        ZStack {
            Color.gray.opacity(0.15)
            Image(systemName: "photo").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Topic row / list

struct TopicRow: View {
    let topic: Topic
    var body: some View {
        HStack(spacing: 12) {
            DecodedImage(remoteUrl: topic.coverRemoteUrl)
                .frame(width: 96, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                Text(topic.title).font(.subheadline).lineLimit(2)
                HStack(spacing: 8) {
                    if topic.hasVideo { tag("视频") }
                    else if topic.hasPic { tag("图片") }
                    Text(topic.nickname).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("👁 \(formatCount(topic.viewCount))  💬 \(formatCount(topic.commentCount))  ❤️ \(formatCount(topic.likeCount))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
    private func tag(_ t: String) -> some View {
        Text(t).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15)).clipShape(Capsule())
    }
}

struct PagedTopicList: View {
    let loader: (Int) async throws -> PageResult<Topic>
    @State private var topics: [Topic] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
                Button("重试") { Task { await reload() } }
            }
            ForEach(topics) { topic in
                NavigationLink(value: topic.topicId) { TopicRow(topic: topic) }
                    .onAppear {
                        if topic.topicId == topics.last?.topicId, hasMore, !loading {
                            Task { await loadMore() }
                        }
                    }
            }
            if loading {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if !topics.isEmpty && !hasMore {
                Text("— 没有更多了 —").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .refreshable { await reload() }
        .task { if topics.isEmpty { await reload() } }
    }

    private func reload() async {
        page = 1; hasMore = true; error = nil; loading = true
        do {
            let r = try await loader(1)
            topics = r.items; hasMore = r.hasMore
        } catch { self.error = error.localizedDescription }
        loading = false
    }
    private func loadMore() async {
        loading = true
        do {
            let r = try await loader(page + 1)
            page += 1
            topics += r.items; hasMore = r.hasMore
        } catch { self.error = error.localizedDescription }
        loading = false
    }
}

// MARK: - Home

struct HomeView: View {
    @State private var tab = 0
    private let tabs = ["热帖", "新闻", "关注", "原创", "推荐"]
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(tabs.indices, id: \.self) { Text(tabs[$0]).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            switch tab {
            case 0:
                PagedTopicList { try await API.hotTopics(page: $0) }
            case 1:
                PagedTopicList { try await API.newsTopics(page: $0) }
            case 2:
                FollowingListView()
            case 3:
                PagedTopicList { try await API.originalTopics(page: $0) }
            default:
                PagedTopicList { try await API.recommendTopics(page: $0) }
            }
        }
        .navigationTitle("海角社区")
    }
}

// MARK: - Following

struct FollowingListView: View {
    @State private var users: [FollowingUser] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(users) { user in
                NavigationLink(value: UserRef(id: user.userId, nickname: user.nickname)) {
                    HStack(spacing: 12) {
                        Circle().fill(Color.accentColor.opacity(0.2))
                            .frame(width: 44, height: 44)
                            .overlay(Text(String(user.nickname.prefix(1))).font(.headline))
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(user.nickname).font(.subheadline).bold()
                                if user.vip > 0 {
                                    Text("VIP\(user.vip)").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                            Text("粉丝: \(formatCount(user.fansCount))").font(.caption).foregroundStyle(.secondary)
                            if !user.description.isEmpty {
                                Text(user.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .onAppear {
                    if user.userId == users.last?.userId, hasMore, !loading {
                        Task { await loadMore() }
                    }
                }
            }
            if loading { HStack { Spacer(); ProgressView(); Spacer() } }
        }
        .listStyle(.plain)
        .refreshable { await reload() }
        .task { if users.isEmpty { await reload() } }
    }
    private func reload() async {
        page = 1; hasMore = true; error = nil; loading = true
        do {
            let r = try await API.followingUsers(page: 1)
            users = r.items; hasMore = r.hasMore
        } catch { self.error = error.localizedDescription }
        loading = false
    }
    private func loadMore() async {
        loading = true
        do {
            let r = try await API.followingUsers(page: page + 1)
            page += 1; users += r.items; hasMore = r.hasMore
        } catch { self.error = error.localizedDescription }
        loading = false
    }
}

struct UserRef: Hashable {
    let id: Int
    let nickname: String
}

// MARK: - User profile

struct UserProfileView: View {
    let user: UserRef
    @ObservedObject private var session = Session.shared
    @State private var type = 1
    @State private var following: Bool?   // nil=未知/加载中
    @State private var followBusy = false
    @State private var followError: String?
    private var isSelf: Bool { session.userId == String(user.id) }
    var body: some View {
        VStack(spacing: 0) {
            if !isSelf {
                HStack {
                    Button {
                        Task { await toggleFollow() }
                    } label: {
                        if followBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(following == true ? "已关注" : "关注",
                                  systemImage: following == true ? "checkmark" : "plus")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(following == true ? .gray : .accentColor)
                    .disabled(followBusy)
                    if let followError {
                        Text(followError).font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                }
                .padding(.horizontal).padding(.top, 8)
            }
            Picker("", selection: $type) {
                Text("最新").tag(1)
                Text("帖子").tag(0)
                Text("精华").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            PagedTopicList { page in try await API.userTopics(userId: user.id, type: type, page: page) }
                .id(type)
        }
        .navigationTitle(user.nickname.isEmpty ? "用户主页" : user.nickname)
        .task { await loadFollowState() }
    }

    private func loadFollowState() async {
        guard session.isLoggedIn, !isSelf else { return }
        following = try? await API.isFollowing(userId: user.id, nickname: user.nickname)
    }

    private func toggleFollow() async {
        guard session.isLoggedIn else {
            followError = "请先在「我的」登录"
            return
        }
        followBusy = true; followError = nil
        do {
            if following == true {
                try await API.unfollowUser(userId: user.id)
                following = false
            } else {
                try await API.followUser(userId: user.id)
                following = true
            }
        } catch {
            followError = error.localizedDescription
        }
        followBusy = false
    }
}

// MARK: - Search

struct SearchView: View {
    @State private var keyword = ""
    @State private var submitted = ""
    var body: some View {
        Group {
            if submitted.isEmpty {
                ContentUnavailableView("搜索帖子", systemImage: "magnifyingglass")
            } else {
                PagedTopicList { page in
                    let items = try await API.search(key: submitted, page: page)
                    return PageResult(items: items, hasMore: items.count >= 20)
                }
                .id(submitted)
            }
        }
        .navigationTitle("搜索")
        .searchable(text: $keyword, prompt: "关键词")
        .onSubmit(of: .search) { submitted = keyword.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - Favorites

struct FavoritesView: View {
    @AppStorage("folderId") private var folderId = ""
    var body: some View {
        Group {
            if folderId.isEmpty {
                ContentUnavailableView("请先在设置中配置收藏夹 ID", systemImage: "star")
            } else {
                PagedTopicList { try await API.favoriteTopics(folderId: folderId, page: $0) }
                    .id(folderId)
            }
        }
        .navigationTitle("我的收藏")
    }
}

// MARK: - Settings / login

struct SettingsView: View {
    @ObservedObject private var session = Session.shared
    @State private var username = Keychain.get("loginUsername") ?? ""
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @AppStorage("folderId") private var folderId = ""
    @AppStorage("pids") private var pids = ""

    var body: some View {
        Form {
            Section("账号") {
                if session.isLoggedIn {
                    LabeledContent("已登录", value: session.username ?? "-")
                    Button("退出登录", role: .destructive) { session.logout() }
                } else {
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码", text: $password)
                    Button(busy ? "登录中…" : "登录") { Task { await login() } }
                        .disabled(busy || username.isEmpty || password.isEmpty)
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            Section("收藏夹") {
                TextField("收藏夹 folderId", text: $folderId)
                    .keyboardType(.numberPad)
            }
            Section("视频 PID") {
                TextField("用逗号分隔多个 PID", text: $pids)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("获取视频链接时作为 resource_id 使用；不填则用帖子 ID")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("关于") {
                LabeledContent("版本", value: "0.1.0")
            }
        }
        .navigationTitle("我的")
    }

    private func login() async {
        busy = true; message = nil
        do {
            try await API.login(username: username.trimmingCharacters(in: .whitespaces), password: password)
            message = "登录成功"
            password = ""
        } catch {
            message = "登录失败: \(error.localizedDescription)"
        }
        busy = false
    }
}
