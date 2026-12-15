import Foundation

@MainActor
protocol UserSource: AnyObject {
    func userInfo(uid: Int) async throws -> UserProfile
    func userDiscussions(uid: Int, page: Int) async throws -> [UserDiscussion]
    func userComments(uid: Int, page: Int) async throws -> [UserComment]
    func setFollowing(_ follow: Bool, uid: Int) async throws
}

extension SiteClient: UserSource {}

/// 用户主页：资料、帖子 / 评论（每页 15 条）、关注
@MainActor
final class UserModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case posts = "帖子"
        case comments = "评论"
        var id: String { rawValue }
    }

    static let perPage = 15

    @Published private(set) var uid: Int?
    @Published private(set) var profile: UserProfile?
    @Published private(set) var posts: [UserDiscussion] = []
    @Published private(set) var comments: [UserComment] = []
    @Published var tab: Tab = .posts { didSet { if tab != oldValue, loadedPages[tab] == nil { loadMore() } } }
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    /// 是否已关注；站点资料里没有这个字段时为 nil（按未关注显示）
    @Published private(set) var isFollowing: Bool?
    @Published private(set) var isTogglingFollow = false

    private var loadedPages: [Tab: Int] = [:]
    private var loadingTabs: Set<Tab> = []
    private var loadToken = 0
    private let source: UserSource

    init(source: UserSource) {
        self.source = source
    }

    func hasMore(_ tab: Tab) -> Bool {
        guard let profile else { return false }
        let total = (tab == .posts ? profile.nPost : profile.nComment) ?? 0
        return (loadedPages[tab] ?? 0) * Self.perPage < total
    }

    func open(uid: Int) {
        guard uid > 0 else { return }
        loadToken += 1
        let token = loadToken
        self.uid = uid
        profile = nil
        posts = []
        comments = []
        loadedPages = [:]
        loadingTabs = []
        error = nil
        isFollowing = nil
        isTogglingFollow = false
        isLoading = true
        Task {
            do {
                let info = try await source.userInfo(uid: uid)
                guard token == loadToken else { return }
                profile = info
                isFollowing = info.followed
                isLoading = false
                loadMore()
            } catch {
                guard token == loadToken else { return }
                isLoading = false
                report(error)
            }
        }
    }

    func close() {
        loadToken += 1
        uid = nil
        profile = nil
        posts = []
        comments = []
        loadedPages = [:]
        loadingTabs = []
        error = nil
        isFollowing = nil
        isTogglingFollow = false
    }

    /// 加载当前分栏的下一页
    func loadMore() {
        let tab = tab
        guard let uid, hasMore(tab), !loadingTabs.contains(tab) else { return }
        let token = loadToken
        let page = (loadedPages[tab] ?? 0) + 1
        loadingTabs.insert(tab)
        Task {
            defer { if token == loadToken { loadingTabs.remove(tab) } }
            do {
                switch tab {
                case .posts:
                    let list = try await source.userDiscussions(uid: uid, page: page)
                    guard token == loadToken else { return }
                    let seen = Set(posts.map(\.id))
                    posts += list.filter { !seen.contains($0.id) }
                case .comments:
                    let list = try await source.userComments(uid: uid, page: page)
                    guard token == loadToken else { return }
                    let seen = Set(comments.map(\.id))
                    comments += list.filter { !seen.contains($0.id) }
                }
                loadedPages[tab] = page
            } catch {
                guard token == loadToken else { return }
                report(error)
            }
        }
    }

    func isLoading(_ tab: Tab) -> Bool { loadingTabs.contains(tab) }

    func toggleFollow() {
        guard let uid, !isTogglingFollow else { return }
        let token = loadToken
        let target = !(isFollowing ?? false)
        isTogglingFollow = true
        Task {
            defer { if token == loadToken { isTogglingFollow = false } }
            do {
                try await source.setFollowing(target, uid: uid)
                guard token == loadToken else { return }
                isFollowing = target
            } catch {
                guard token == loadToken else { return }
                report(error)
            }
        }
    }

    func dismissError() { error = nil }

    private func report(_ error: Error) {
        let e = SiteError.from(error)
        if !e.isSilent { self.error = e.localizedDescription }
    }
}
