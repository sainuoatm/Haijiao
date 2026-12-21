import SwiftUI

@main
struct HaijiaoApp: App {
    @ObservedObject private var session = Session.shared
    var body: some Scene {
        WindowGroup {
            if session.isLoggedIn {
                MainTabView()
            } else {
                NavigationStack { SettingsView() }
            }
        }
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            NavigationStack {
                HomeView()
                    .navigationDestination(for: Int.self) { TopicDetailView(topicId: $0) }
                    .navigationDestination(for: UserRef.self) { UserProfileView(user: $0) }
            }
            .tabItem { Label("首页", systemImage: "house") }

            NavigationStack {
                SearchView()
                    .navigationDestination(for: Int.self) { TopicDetailView(topicId: $0) }
                    .navigationDestination(for: UserRef.self) { UserProfileView(user: $0) }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }

            NavigationStack {
                FavoritesView()
                    .navigationDestination(for: Int.self) { TopicDetailView(topicId: $0) }
                    .navigationDestination(for: UserRef.self) { UserProfileView(user: $0) }
            }
            .tabItem { Label("收藏", systemImage: "star") }

            NavigationStack {
                FollowingListView()
                    .navigationTitle("关注")
                    .navigationDestination(for: Int.self) { TopicDetailView(topicId: $0) }
                    .navigationDestination(for: UserRef.self) { UserProfileView(user: $0) }
            }
            .tabItem { Label("关注", systemImage: "person.2") }

            NavigationStack { SettingsView() }
                .tabItem { Label("我的", systemImage: "person.circle") }
        }
    }
}
