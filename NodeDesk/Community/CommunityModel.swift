import Foundation

@MainActor
protocol CommunitySource: AnyObject {
    func rulings(page: Int) async throws -> RulingPage
    func links(_ kind: LinkPage, force: Bool) async throws -> [SiteLink]
    func findUsers(name: String) async throws -> [FanMember]
}

extension SiteClient: CommunitySource {}

/// 社区广场：管理记录、合作商家、友站、找人
@MainActor
final class CommunityModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case ruling = "管理记录"
        case providers = "合作商家"
        case friends = "友站"
        case find = "找人"
        var id: String { rawValue }
    }

    @Published var tab: Tab = .ruling { didSet { if tab != oldValue, !isPreparing { load() } } }
    @Published private(set) var rulings: [RulingRecord] = []
    @Published private(set) var rulingPage = 1
    @Published private(set) var rulingPages = 1
    @Published private(set) var providers: [SiteLink] = []
    @Published private(set) var friends: [SiteLink] = []
    @Published var findName = ""
    @Published private(set) var found: [FanMember]?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let source: CommunitySource
    private var loadToken = 0
    private var isPreparing = false
    private var task: Task<Void, Never>?

    init(source: CommunitySource) {
        self.source = source
    }

    /// 从命令面板进来：先切好 tab / 找人名字，不加载；由调用方决定什么时候 load
    func prepare(tab: Tab, findName: String?) {
        isPreparing = true
        self.tab = tab
        isPreparing = false
        if let findName { self.findName = findName }
    }

    func setRulingPage(_ page: Int) {
        let page = min(max(1, page), rulingPages)
        guard page != rulingPage else { return }
        rulingPage = page
        load()
    }

    func search() {
        guard tab == .find else { tab = .find; return }
        load()
    }

    /// 加载当前 tab。找人只在提交名字时查
    func load(force: Bool = false) {
        loadToken += 1
        task?.cancel()
        let token = loadToken
        let tab = tab, page = rulingPage, name = findName
        if tab == .find, SiteClient.findPath(name) == nil {
            isLoading = false
            error = nil
            found = nil
            return
        }
        isLoading = true
        error = nil
        task = Task {
            do {
                switch tab {
                case .ruling:
                    let result = try await source.rulings(page: page)
                    guard token == loadToken else { return }
                    rulingPages = result.totalPages
                    // 总页数变少了、当前页越界：回到最后一页重新取
                    if page > result.totalPages {
                        rulingPage = result.totalPages
                        load(force: force)
                        return
                    }
                    rulings = result.records
                case .providers:
                    let list = try await source.links(.providers, force: force)
                    guard token == loadToken else { return }
                    providers = list
                case .friends:
                    let list = try await source.links(.friends, force: force)
                    guard token == loadToken else { return }
                    friends = list
                case .find:
                    let list = try await source.findUsers(name: name)
                    guard token == loadToken else { return }
                    found = list
                }
                isLoading = false
            } catch {
                guard token == loadToken else { return }
                isLoading = false
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e.localizedDescription }
            }
        }
    }

    /// 换账号 / 退出登录：管理记录要登录，旧数据不能留给新账号
    func reset() {
        loadToken += 1
        task?.cancel()
        rulings = []
        rulingPage = 1
        rulingPages = 1
        found = nil
        isLoading = false
        error = nil
    }
}
