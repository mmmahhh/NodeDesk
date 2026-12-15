import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum SidebarItem: Hashable {
    case channel(String)
    case inbox
    case community
}

enum DetailItem: Equatable {
    case none, post, conversation, user, account
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// 会话、用户、选中项、未读轮询、外观（Task 8/9，R1/R9）。
@MainActor
final class AppModel: ObservableObject {
    static let appearanceKey = "appearance"
    /// 取不到站点配置时的内置版块
    static let fallbackCategories: [Category] = [
        ("daily", "日常"), ("tech", "技术"), ("info", "情报"), ("review", "测评"), ("trade", "交易"), ("carpool", "拼车"),
        ("promotion", "推广"), ("life", "生活"), ("dev", "Dev"), ("photo-share", "贴图"), ("expose", "曝光"), ("sandbox", "沙盒"),
    ].map { Category(key: $0.0, cn_text: $0.1, adminOnly: nil) }

    let bridge: SiteBridge
    let client: SiteClient
    let feed: FeedModel
    let prefs = Preferences()
    let exporter: ExportModel
    let polls: PollModel
    /// 第三方全量管理记录索引（只在点开「管理记录」时请求）
    let rulingIndex = RulingIndexService()
    private var autoCheckIns = AutoCheckInLedger()
    private var autoCheckInTimer: Task<Void, Never>?
    /// 自动签到的定时检查间隔（跨零点补签；不依赖未读轮询和通知开关）
    static let autoCheckInInterval: Duration = .seconds(600)
    let reader: ReaderModel
    let inbox: InboxModel
    let users: UserModel
    let account: AccountModel
    let community: CommunityModel

    @Published private(set) var sessionID = 0
    @Published private(set) var user: CurrentUser?
    /// 自己的等级、鸡腿、星辰（侧栏账户卡片用）
    @Published private(set) var myProfile: UserProfile?
    /// ⌘K：让侧栏搜索框获得焦点
    @Published private(set) var categories: [Category] = AppModel.fallbackCategories
    @Published private(set) var unread = UnreadCounts.zero
    @Published private(set) var isSigningOut = false
    @Published private(set) var statusMessage: String?
    @Published var selection: SidebarItem? = .channel("all") {
        didSet { selectionChanged(from: oldValue) }
    }
    @Published var detail: DetailItem = .none
    @Published var showLogin = false
    @Published var showOpenLink = false
    /// ⌘L 输入框预先填入的剪贴板链接
    var openLinkPrefill = ""
    @Published var appearance: Appearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            NSApp.appearance = appearance.nsAppearance
        }
    }

    let compose: ComposeModel
    let uploads: ImageUploadModel
    let notifier = Notifier()
    private var poller: UnreadPoller!
    private var forwarders: [AnyCancellable] = []
    static let notificationsKey = "notificationsEnabled"
    @Published var notificationsEnabled = UserDefaults.standard.object(forKey: AppModel.notificationsKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Self.notificationsKey)
            poller.notificationsEnabled = notificationsEnabled
            poller.setForeground(poller.isForeground)
        }
    }
    var notificationsDenied: Bool { notifier.isDenied }
    private var started = false

    init() {
        bridge = SiteBridge()
        client = SiteClient(transport: bridge)
        feed = FeedModel(source: client)
        reader = ReaderModel(source: client)
        inbox = InboxModel(source: client)
        users = UserModel(source: client)
        account = AccountModel(source: client)
        exporter = ExportModel(source: client)
        polls = PollModel(create: { [client] in try await client.createPoll($0) })
        community = CommunityModel(source: client)
        uploads = ImageUploadModel()
        // 测试里不碰真实的发帖草稿
        compose = ComposeModel(source: client, defaults: Self.isRunningTests ? UserDefaults(suiteName: "NodeDeskTests.compose")! : .standard)
        appearance = UserDefaults.standard.string(forKey: Self.appearanceKey).flatMap(Appearance.init) ?? .system
        inbox.onViewedChange = { [weak self] in self?.refreshUnread() }
        account.onCheckedIn = { [weak self] in self?.loadMyProfile() }
        reader.onOpened = { [weak self] in self?.recordRead($0) }
        compose.sessionProvider = { [weak self] in self?.sessionID ?? -1 }
        poller = UnreadPoller(
            fetch: { [client] in try await client.unreadCount() },
            onCounts: { [weak self] in self?.unread = $0 },
            deliver: { [weak self] notice in
                guard let self else { return }
                self.notifier.deliver(notice, session: self.sessionID)
            })
        poller.notificationsEnabled = notificationsEnabled
        notifier.onOpen = { [weak self] tab, session in
            guard let self, session == self.sessionID else { return }
            // 分栏和侧栏本来就选中时不会触发加载：显式加载
            let unchanged = self.inbox.tab == tab && self.selection == .inbox
            self.inbox.tab = tab
            self.selection = .inbox
            if unchanged { self.inbox.load(tab) }
        }
        notifier.activate()
        // 上传进度变化时让依赖 app 的视图（回复框、发帖窗口）刷新
        forwarders.append(uploads.objectWillChange.sink { [weak self] in self?.objectWillChange.send() })
        wirePreferences()
    }

    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var canWrite: Bool { user != nil && !isSigningOut }

    func categoryName(_ key: String) -> String {
        switch key {
        case "all": "全部讨论"
        case "award": "精品推荐"
        case FeedModel.hotChannel: "热门榜单"
        case FeedModel.lotteryChannel: "抽奖福利"
        default: categories.first { $0.key == key }?.cn_text ?? key
        }
    }

    // MARK: - 启动

    /// 隐藏网页视图进入视图树之后调用
    func start() {
        guard !started else { return }
        started = true
        NSApp.appearance = appearance.nsAppearance
        bridge.start()
        feed.select(category: "all")
        Task { await refreshAccount() }
    }

    /// 读首页配置：当前用户和版块列表
    func refreshAccount() async {
        let session = sessionID
        do {
            let config = try await client.refreshConfig()
            guard session == sessionID else { return }
            apply(config)
        } catch {
            guard session == sessionID else { return }
            let e = SiteError.from(error)
            if !e.isSilent { statusMessage = e.localizedDescription }
        }
    }

    private func apply(_ config: SiteConfig) {
        statusMessage = nil
        if let list = config.allCategory?.filter({ $0.adminOnly != true }), !list.isEmpty {
            categories = list
        }
        let wasLoggedIn = user != nil
        if config.user?.member_id != user?.member_id { myProfile = nil }
        user = config.user
        if compose.owner != user?.member_id { polls.cancel() }   // 换号：没发出的投票作废
        compose.setOwner(user?.member_id)
        loadMyProfile()
        runAutoCheckIn()
        if user != nil, !wasLoggedIn {
            startPolling()
            Task { await notifier.requestAuthorization(); objectWillChange.send() }
        }
    }

    func focusSearch() { showPalette = true }

    // MARK: - 偏好、导出、自动签到

    private func wirePreferences() {
        exporter.sessionProvider = { [weak self] in self?.sessionID ?? -1 }
        polls.sessionProvider = { [weak self] in self?.sessionID ?? -1 }
        forwarders.append(prefs.objectWillChange.sink { [weak self] in self?.objectWillChange.send() })
        forwarders.append(exporter.objectWillChange.sink { [weak self] in self?.objectWillChange.send() })
        // @Published 在 willSet 时发出新值：直接用发出的值，不读属性
        forwarders.append(prefs.$rules.combineLatest(prefs.$blockedUsers).sink { [weak self] rules, users in
            self?.feed.contentFilter = ContentFilter(rules: rules, blockedUsers: users)
        })
        forwarders.append(prefs.$hidePromotion.sink { [weak self] in self?.feed.hidePromotion = $0 })
        forwarders.append(prefs.$imageFormat.sink { [weak self] in self?.uploads.insertFormat = $0 })
        forwarders.append(prefs.$autoCheckIn.dropFirst().sink { [weak self] on in
            guard let self else { return }
            if on { Task { @MainActor in self.runAutoCheckIn() } } else { self.account.cancelAutoCheckIn() }
        })
        // 登录、退出、换号：进行中的导出作废
        forwarders.append($sessionID.dropFirst().sink { [weak self] _ in self?.exporter.cancel(); self?.polls.cancel() })
        guard !Self.isRunningTests else { return }
        forwarders.append(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.runAutoCheckIn() } })
        autoCheckInTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.autoCheckInInterval)
                self?.runAutoCheckIn()
            }
        }
    }

    /// 每日自动签到：开关打开、已登录、今天没签、这次运行里今天还没试过这个账号
    func runAutoCheckIn() {
        guard !Self.isRunningTests, canWrite, let uid = user?.member_id else { return }
        _ = autoCheckIns.run(enabled: prefs.autoCheckIn, uid: uid, isDoneToday: account.isCheckedInToday(uid: uid), now: Date()) {
            account.checkIn(random: true, uid: uid, stillWanted: { [weak self] in
                guard let self else { return false }
                return self.prefs.autoCheckIn && self.canWrite && self.user?.member_id == uid
            })
        }
    }

    /// 导出当前帖子为 Markdown：先选位置和范围，读完所有需要的页再写
    func exportMarkdown() {
        guard detail == .post, let id = reader.postId, let info = reader.info, !exporter.isExporting else { return }
        let session = sessionID
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = MarkdownExport.fileName(title: info.title, postId: id)
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: ExportScope.allCases.map(\.title))
        popup.selectItem(at: ExportScope.allCases.firstIndex(of: prefs.exportScope) ?? 0)
        let label = NSTextField(labelWithString: "导出范围：")
        let row = NSStackView(views: [label, popup])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = row
        // 面板是模态的：期间登录 / 退出 / 换号了，这次导出作废
        guard panel.runModal() == .OK, let url = panel.url, sessionID == session, !isSigningOut else { return }
        let scope = ExportScope.allCases[max(popup.indexOfSelectedItem, 0)]
        exporter.export(postId: id, scope: scope, to: url)
    }

    // MARK: - 命令面板

    @Published var showPalette = false
    /// 面板收起后要执行的动作（ContentView 的 sheet onDismiss 调 runPendingPaletteAction）
    private(set) var pendingPaletteAction: PaletteAction?

    func closePalette(then action: PaletteAction) {
        pendingPaletteAction = action
        showPalette = false
    }

    func runPendingPaletteAction() {
        guard let action = pendingPaletteAction else { return }
        pendingPaletteAction = nil
        perform(action)
    }
    let searchHistory = SearchHistory(defaults: .standard)
    let readingHistory = ReadingHistory(defaults: .standard)

    func removeSearchHistory(_ entry: SearchHistory.Entry) {
        searchHistory.remove(entry)
        objectWillChange.send()
    }

    func clearSearchHistory() {
        searchHistory.clear()
        objectWillChange.send()
    }

    func clearReadingHistory() {
        readingHistory.clear()
        objectWillChange.send()
    }

    /// 执行面板条目；搜索词无效（超长）返回 false。发帖窗口由视图打开
    @discardableResult
    func perform(_ action: PaletteAction) -> Bool {
        switch action {
        case .search(let query, let scope):
            // 先校验，再切回帖子列表（切换会清掉搜索），最后带范围搜索
            guard SiteClient.normalizedQuery(query) != nil else { return false }
            if !isOnFeed { selection = .channel(feed.category) }
            guard feed.search(query, scope: scope) else { return false }
            searchHistory.record(query, scope: scope)
        case .openPost(let id):
            openPost(id)
        case .openLink(let text):
            openLink(in: text)
        case .channel(let key):
            // 已在这个频道时改 selection 不会触发切换，搜索要自己清掉
            if selection == .channel(key) { feed.select(category: key) } else { selection = .channel(key) }
        case .community(let tab, let name):
            community.prepare(tab: tab, findName: name)
            if selection == .community { community.load() } else { selection = .community }
        case .inbox:
            if user == nil { showLogin = true } else { selection = .inbox }
        case .compose:
            break
        case .myProfile:
            if let uid = user?.member_id { openUser(uid) } else { showLogin = true }
        case .account(let tab):
            openAccount(tab)
        case .checkIn:
            guard let uid = user?.member_id else { showLogin = true; return true }
            if !account.isCheckedInToday(uid: uid) { account.checkIn(random: true, uid: uid) }
        case .toggleAppearance:
            appearance = appearance == .dark ? .light : .dark
        case .exportMarkdown:
            exportMarkdown()
        case .openSite(let path):
            if let url = URL(string: "https://www.nodeseek.com" + path) { NSWorkspace.shared.open(url) }
        }
        return true
    }

    private func recordRead(_ page: PostPage) {
        readingHistory.record(ReadingHistory.Entry(
            postId: page.postId, title: page.title,
            categoryName: page.categoryWord ?? page.category.map(categoryName) ?? "",
            author: page.op.name, readAt: Date()))
        objectWillChange.send()   // 面板开着时最近阅读也要刷新
    }

    /// 只让最新一次请求落地：签到前发出的旧请求晚回来时不会盖掉签到后的新余额
    private var profileToken = 0

    func loadMyProfile() {
        profileToken += 1
        guard let uid = user?.member_id else { myProfile = nil; return }
        let session = sessionID, token = profileToken
        Task {
            guard let p = try? await client.userInfo(uid: uid), session == sessionID, token == profileToken,
                  user?.member_id == uid else { return }
            myProfile = p
        }
    }

    // MARK: - 登录 / 退出

    /// 登录窗口每加载完一页调用：读到用户就算登录成功
    func loginPageFinished() async {
        let session = sessionID
        guard let config = try? await client.refreshConfig(), session == sessionID, config.user != nil else { return }
        showLogin = false
        sessionID += 1
        client.cache.invalidateAll()
        inbox.reset()
        // 换账号：旧账号发起、还没完成的点赞 / 投喂 / 收藏、上传、发帖草稿都作废
        reader.resetActions()
        reader.pollUnknown = []
        reader.clearBadges()
        uploads.cancelAll()
        compose.reset()
        poller.reset()
        account.reset()
        community.reset()
        if selection == .community { community.load() }
        if detail == .user || detail == .account { detail = .none }
        // 访客时打开的帖子带的是访客态（未赞、未收藏）：按新会话重新打开
        if detail == .post, let id = reader.postId { reader.open(postId: id) }
        users.close()
        apply(config)
        startPolling()
        // 不在帖子频道时不刷新隐藏的列表（热门要采样多页）；回到频道时会重新加载
        if isOnFeed { feed.refresh() }
    }

    func signOut() async {
        guard !isSigningOut else { return }
        // 1. 换会话、停轮询、关闭请求入口（R9）
        sessionID += 1
        isSigningOut = true
        stopPolling()
        bridge.stopAccepting()
        // 2. 清空账号相关状态
        inbox.reset()
        reader.reset()
        users.close()
        account.reset()
        community.reset()
        uploads.cancelAll()
        compose.reset()
        if detail != .none { detail = .none }
        user = nil
        myProfile = nil
        unread = .zero
        client.cache.invalidateAll()
        // 3. 删除站点数据
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types).filter { $0.displayName.contains("nodeseek") }
        await store.removeData(ofTypes: types, for: records)
        // 4. 重新开放
        do {
            try await bridge.resumeAccepting()
        } catch {
            statusMessage = SiteError.from(error).localizedDescription
        }
        isSigningOut = false
        if isOnFeed { feed.reload() }
        await refreshAccount()
    }

    // MARK: - 未读轮询

    func appBecameActive() {
        poller.setForeground(true)
        runAutoCheckIn()
    }

    func appResignedActive() {
        poller.setForeground(false)
    }

    private func startPolling() {
        guard !isSigningOut, user != nil else { return }
        poller.enable()
    }

    private func stopPolling() {
        poller.reset()
    }

    func refreshUnread() {
        poller.refreshNow()
    }

    // MARK: - 导航

    var isOnFeed: Bool {
        if case .channel? = selection { true } else { false }
    }

    private func selectionChanged(from old: SidebarItem?) {
        guard selection != old else { return }
        switch selection {
        case .channel(let key)?:
            feed.select(category: key)
        case .inbox?:
            feed.stop()
            inbox.load(inbox.tab)
        case .community?:
            feed.stop()
            community.load()
        case nil:
            break
        }
    }

    func openPost(_ id: Int, floor: Int? = nil, page: Int? = nil) {
        if reader.postId == id, let floor, reader.comments.contains(where: { $0.floor == floor }) {
            reader.scroll(to: floor)
        } else {
            reader.open(postId: id, floor: floor, page: page)
        }
        if let item = feed.items.first(where: { $0.postId == id }) { feed.markRead(item) }
        detail = .post
    }

    /// 打开文字里的帖子链接；没有帖子链接返回 false
    @discardableResult
    func openLink(in text: String) -> Bool {
        guard case let .openPost(id, page, floor)? = ReaderNavigationPolicy.postLink(in: text) else { return false }
        openPost(id, floor: floor, page: floor == nil ? page : nil)
        return true
    }

    /// ⌘L：总是弹出输入框；剪贴板里有帖子链接就预先填好，回车打开
    /// （以前直接打开，剪贴板里正好是当前帖子时看起来像只刷新了一下）
    func openClipboardLink() {
        let clip = NSPasteboard.general.string(forType: .string) ?? ""
        openLinkPrefill = ReaderNavigationPolicy.postLink(in: clip) == nil ? "" : clip.trimmingCharacters(in: .whitespacesAndNewlines)
        showOpenLink = true
    }

    func openConversation(_ uid: Int) {
        inbox.openConversation(with: uid)
        detail = .conversation
    }

    func openUser(_ uid: Int) {
        users.open(uid: uid)
        detail = .user
    }

    func openAccount(_ tab: AccountModel.Tab) {
        guard let uid = user?.member_id else { showLogin = true; return }
        account.open(uid: uid, tab: tab)
        detail = .account
    }

    func closeDetail() {
        reader.close()
        users.close()
        account.close()
        inbox.closeConversation()
        detail = .none
    }

    /// 讨论流里的上一篇 / 下一篇
    func adjacentPost(_ offset: Int) -> FeedItem? {
        let items = feed.visibleItems(keeping: detail == .post ? reader.postId : nil)
        guard let id = reader.postId, let index = items.firstIndex(where: { $0.postId == id }) else {
            return offset > 0 ? items.first : nil
        }
        let target = index + offset
        return items.indices.contains(target) ? items[target] : nil
    }

    func step(_ offset: Int) {
        if let item = adjacentPost(offset) { openPost(item.postId) }
    }

    func refresh() {
        switch selection {
        case .inbox?: inbox.load(inbox.tab)
        case .community?: community.load(force: true)
        default: feed.refresh()
        }
        if detail == .post { reader.refresh() }
        if detail == .conversation, let uid = inbox.currentPeer { inbox.openConversation(with: uid) }
        if detail == .user, let uid = users.uid { users.open(uid: uid) }
        if detail == .account, let uid = user?.member_id {
            client.cache.invalidate(where: { $0 == "user:\(uid):info" })   // 等级进度用的鸡腿数也刷新
            loadMyProfile()
            account.load()
        }
    }
}
