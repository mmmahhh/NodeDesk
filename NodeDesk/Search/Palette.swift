import Foundation

/// 命令面板里一条能执行的东西
enum PaletteAction: Equatable {
    case search(query: String, scope: String?)
    case openPost(Int)
    /// 输入框里粘贴的帖子链接（保留页码和楼层）
    case openLink(String)
    case channel(String)
    case community(CommunityModel.Tab, findName: String? = nil)
    case inbox
    case compose
    case myProfile
    case account(AccountModel.Tab)
    case checkIn
    case toggleAppearance
    case openSite(String)
    case exportMarkdown
}

struct PaletteItem: Identifiable, Equatable {
    enum Icon: Equatable { case symbol(String), history, reading }

    let id: String
    let title: String
    var hint = ""
    let icon: Icon
    let action: PaletteAction
    /// 搜索历史条目可单独删除
    var historyEntry: SearchHistory.Entry?
}

struct PaletteSection: Identifiable, Equatable {
    enum Kind: Equatable { case history, reading, commands, results }
    let kind: Kind
    let title: String
    let items: [PaletteItem]
    var id: String { title }
}

/// 面板内容（纯函数，便于测试）
@MainActor
enum Palette {
    struct Input {
        var query = ""
        var scope: String?
        var history: [SearchHistory.Entry] = []
        var reading: [ReadingHistory.Entry] = []
        var loaded: [FeedItem] = []
        var categories: [Category] = []
        var isLoggedIn = false
        var isReadingPost = false
        var checkedInToday = false
        var scopeName: (String) -> String = { $0 }
    }

    static let emptyHistoryLimit = 10
    static let emptyReadingLimit = 8
    static let matchLimit = 8

    static func sections(_ input: Input) -> [PaletteSection] {
        let q = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? emptySections(input) : resultSections(q, input)
    }

    /// 键盘上下移动用的扁平列表
    static func flat(_ sections: [PaletteSection]) -> [PaletteItem] { sections.flatMap(\.items) }

    /// 选中的条目还在就用它，否则第一条
    static func selectedIndex(_ id: String?, in items: [PaletteItem]) -> Int {
        id.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
    }

    /// 上下移动（循环）后选中的条目 id
    static func moved(_ id: String?, by delta: Int, in items: [PaletteItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let index = (selectedIndex(id, in: items) + delta % items.count + items.count) % items.count
        return items[index].id
    }

    // MARK: 没输入

    private static func emptySections(_ input: Input) -> [PaletteSection] {
        var out: [PaletteSection] = []
        let history = input.history.prefix(emptyHistoryLimit).map { historyItem($0, input) }
        if !history.isEmpty { out.append(PaletteSection(kind: .history, title: "搜索历史", items: history)) }
        let reading = input.reading.prefix(emptyReadingLimit).map(readingItem)
        if !reading.isEmpty { out.append(PaletteSection(kind: .reading, title: "最近阅读", items: reading)) }
        out.append(PaletteSection(kind: .commands, title: "功能入口", items: commands(input).map(\.item)))
        return out
    }

    // MARK: 有输入

    private static func resultSections(_ q: String, _ input: Input) -> [PaletteSection] {
        // 粘贴的是帖子链接：只给「打开帖子」，回车直接打开
        if case let .openPost(id, page, floor)? = ReaderNavigationPolicy.postLink(in: q) {
            let hint = floor.map { "第 \($0) 楼" } ?? "第 \(page) 页"
            return [PaletteSection(kind: .results, title: "链接", items: [
                PaletteItem(id: "link", title: "打开帖子 #\(id)", hint: hint, icon: .symbol("link"), action: .openLink(q)),
            ])]
        }
        let scopeText = input.scope.map { "在「\(input.scopeName($0))」搜索" } ?? "在全站搜索"
        var top = [PaletteItem(id: "search", title: "\(scopeText)「\(q)」", hint: "回车", icon: .symbol("magnifyingglass"),
                               action: .search(query: q, scope: input.scope))]

        let history = input.history
            .compactMap { e in Fuzzy.score(q, e.query).map { (e, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(5).map { historyItem($0.0, input) }
        top += history

        let posts = matchedPosts(q, input).map { p in
            PaletteItem(id: "post:\(p.id)", title: p.title,
                        hint: [p.category, p.author].filter { !$0.isEmpty }.joined(separator: " · "),
                        icon: p.isRead ? .reading : .symbol("doc.text"), action: .openPost(p.id))
        }

        let jumps = channels(input)
            .compactMap { c in Fuzzy.score(q, [Fuzzy.Field(text: c.title), Fuzzy.Field(text: c.key, weight: 0.85)]).map { (c, $0) } }
            .sorted { $0.1 > $1.1 }
            .map { c, _ in PaletteItem(id: "channel:\(c.key)", title: c.title, hint: "版块", icon: .symbol("square.grid.2x2"), action: .channel(c.key)) }
        let cmds = commands(input)
            .compactMap { c in Fuzzy.score(q, [Fuzzy.Field(text: c.item.title), Fuzzy.Field(text: c.keywords, weight: 0.85)]).map { (c.item, $0) } }
            .sorted { $0.1 > $1.1 }.map(\.0)
        let user = PaletteItem(id: "find-user", title: "查找用户「\(q)」", hint: "社区广场", icon: .symbol("person.crop.circle.badge.questionmark"),
                               action: .community(.find, findName: q))

        var out = [PaletteSection(kind: .results, title: "搜索", items: top)]
        if !posts.isEmpty { out.append(PaletteSection(kind: .results, title: "帖子", items: Array(posts))) }
        if !(jumps + cmds).isEmpty { out.append(PaletteSection(kind: .commands, title: "版块与功能", items: jumps + cmds)) }
        out.append(PaletteSection(kind: .results, title: "用户", items: [user]))
        return out
    }

    private struct Post {
        let id: Int
        let title: String
        let category: String
        let author: String
        let isRead: Bool
    }

    /// 帖子：最近阅读 + 当前列表，按 postId 去重，标题 / 作者匹配
    private static func matchedPosts(_ q: String, _ input: Input) -> [Post] {
        let reading = input.reading.map { Post(id: $0.postId, title: $0.title, category: $0.categoryName, author: $0.author, isRead: true) }
        let loaded = input.loaded.map { Post(id: $0.postId, title: $0.title, category: $0.categoryName, author: $0.authorName, isRead: false) }
        var seen = Set<Int>()
        var scored: [(post: Post, score: Double)] = []
        for p in reading + loaded where seen.insert(p.id).inserted {
            let fields = [Fuzzy.Field(text: p.title), Fuzzy.Field(text: p.author, weight: 0.7)]
            if let score = Fuzzy.score(q, fields) { scored.append((p, score)) }
        }
        return scored.sorted { $0.score > $1.score }.prefix(matchLimit).map(\.post)
    }

    // MARK: 条目

    private static func historyItem(_ e: SearchHistory.Entry, _ input: Input) -> PaletteItem {
        PaletteItem(id: "history:\(e.scope ?? "all"):\(e.query)", title: e.query,
                    hint: e.scope.map(input.scopeName) ?? "全站", icon: .history,
                    action: .search(query: e.query, scope: e.scope), historyEntry: e)
    }

    private static func readingItem(_ e: ReadingHistory.Entry) -> PaletteItem {
        PaletteItem(id: "reading:\(e.postId)", title: e.title,
                    hint: [e.categoryName, TimeText.relative(ISO8601DateFormatter().string(from: e.readAt))]
                        .filter { !$0.isEmpty }.joined(separator: "  "),
                    icon: .reading, action: .openPost(e.postId))
    }

    struct Channel { let key: String; let title: String }

    /// 快速跳转：频道 + 各版块
    static func channels(_ input: Input) -> [Channel] {
        [Channel(key: "all", title: "全部讨论"), Channel(key: FeedModel.hotChannel, title: "热门榜单"),
         Channel(key: FeedModel.lotteryChannel, title: "抽奖福利"), Channel(key: "award", title: "精品推荐")]
            + input.categories.map { Channel(key: $0.key, title: $0.cn_text) }
    }

    struct Command { let item: PaletteItem; let keywords: String }

    static func commands(_ input: Input) -> [Command] {
        func cmd(_ id: String, _ title: String, _ hint: String, _ symbol: String, _ action: PaletteAction, _ keywords: String) -> Command {
            Command(item: PaletteItem(id: "cmd:\(id)", title: title, hint: hint, icon: .symbol(symbol), action: action), keywords: keywords)
        }
        // 账号类命令未登录也列出来，执行时弹登录（AppModel.perform）
        var list = [
            cmd("hot", "查看热门榜单", "热榜", "flame", .channel(FeedModel.hotChannel), "hot rb 热榜"),
            cmd("lottery", "查看抽奖福利", "抽奖帖聚合", "gift", .channel(FeedModel.lotteryChannel), "lottery cj 抽奖 福利"),
            cmd("compose", "发布新讨论", "打开编辑器", "plus", .compose, "new post ft 发帖"),
            cmd("inbox", "打开收件箱与私信", "回复 / @我 / 私信", "bell", .inbox, "inbox xx 消息 通知"),
            cmd("ruling", "管理记录", "社区广场", "checkmark.shield", .community(.ruling), "ruling gl 管理 处罚"),
            cmd("providers", "合作商家名录", "社区广场", "storefront", .community(.providers), "provider sj 商家"),
            cmd("friends", "友站链接", "社区广场", "link", .community(.friends), "friends yz 友链"),
            cmd("members", "查找社区用户", "社区广场", "person.crop.circle.badge.questionmark", .community(.find), "member yh 用户"),
            cmd("theme", "切换深浅色", "外观", "circle.lefthalf.filled", .toggleAppearance, "theme dark light 主题 深色 浅色"),
        ]
        if input.isReadingPost {
            list.append(cmd("export", "导出当前帖子为 Markdown", "⌘S", "square.and.arrow.down", .exportMarkdown, "md export dc 导出 保存 markdown"))
        }
        let done = input.isLoggedIn && input.checkedInToday
        let login = input.isLoggedIn ? nil : "需登录"
        list.insert(cmd("checkin", done ? "每日随机签到（今日已签）" : "每日随机签到", login ?? (done ? "已完成" : "鸡腿"),
                        "signature", .checkIn, "checkin qd 签到"), at: 2)
        list += [
            cmd("profile", "我的主页", login ?? "个人空间", "person.circle", .myProfile, "profile zy 主页"),
            cmd("progress", "今日进度与等级", login ?? "等级", "chart.bar", .account(.progress), "level dj 等级 进度"),
            cmd("ledger", "鸡腿账簿与星辰流水", login ?? "成长与资产", "list.bullet.rectangle", .account(.credit), "credit zb 账簿 鸡腿 星辰"),
            cmd("fans", "关注与粉丝", login ?? "社交", "person.2", .account(.fans), "fans gz 关注 粉丝"),
            cmd("settings", "账号与安全设置", "浏览器打开 /setting", "gearshape", .openSite("/setting"), "setting sz 设置 密码 头像"),
        ]
        return list
    }
}
