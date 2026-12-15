import Foundation

/// 热门榜单和抽奖福利的纯逻辑（取自 nodeseek-modern-board，youbilin，MIT）

enum HotRange: String, CaseIterable, Identifiable, Sendable {
    case h6 = "6h", h24 = "24h", d3 = "3d", d7 = "7d", all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h6: "6 小时"
        case .h24: "24 小时"
        case .d3: "3 天"
        case .d7: "7 天"
        case .all: "全部"
        }
    }

    /// 时间窗（小时）；全部为 nil
    var hours: Double? {
        switch self {
        case .h6: 6
        case .h24: 24
        case .d3: 72
        case .d7: 168
        case .all: nil
        }
    }

    /// 全站采样页：按最后回复、按发布时间各取哪几页
    var samplePages: (reply: [Int], post: [Int]) {
        switch self {
        case .h6: ([1, 2, 3], [1, 2])
        case .h24: ([1, 2, 3, 5, 8], [1, 3, 7, 14])
        case .d3: ([1, 2, 5, 10], [1, 8, 20, 38])
        case .d7: ([1, 3, 8, 16], [1, 15, 40, 75])
        case .all: ([1, 3, 8, 18], [1, 25, 65])
        }
    }

    /// "全部"另取精品推荐第 1 页
    var includesAward: Bool { self == .all }

    fileprivate var decay: Double {
        switch self {
        case .h6: 0.55
        case .h24: 0.38
        case .d3: 0.24
        case .d7: 0.16
        case .all: 0.1
        }
    }

    /// 帖子 id 与最新帖相差多少算"新帖"
    fileprivate var idWindow: Double {
        switch self {
        case .h6: 900
        case .h24: 3600
        case .d3: 12_000
        case .d7: 30_000
        case .all: 120_000
        }
    }
}

@MainActor
enum HotScore {
    /// 回复和浏览加权，按距最后活跃的小时数衰减，新帖和精品加成
    static func score(_ item: FeedItem, maxPostId: Int, range: HotRange, now: Date) -> Int {
        let comments = Double(max(0, item.comments)), views = Double(max(0, item.views))
        let base = comments * 11 + comments.squareRoot() * 8 + views.squareRoot() * 2.4 + min(views, 25_000) * 0.015
        var hours = 12.0
        if let date = item.lastActiveISO.flatMap(TimeText.date) {
            hours = max(0.15, now.timeIntervalSince(date) / 3600)
        }
        let decay = 1 / pow(hours + 2, range.decay)
        let gap = Double(max(0, maxPostId - item.postId)), w = range.idWindow
        let freshness = gap <= w * 0.4 ? 1.08 : gap <= w ? 0.96 : gap <= w * 2.5 ? 0.78 : 0.6
        let award = item.isAward ? 1.18 : 1
        return Int((base * decay * freshness * award).rounded())
    }

    /// 合并多页：去重（取回复 / 浏览较大的那份），跳过置顶，按时间窗过滤，按分数、回复数排序
    static func rank(_ pages: [[FeedItem]], range: HotRange, now: Date) -> [FeedItem] {
        var byId: [Int: FeedItem] = [:]
        var maxId = 0
        for item in pages.joined() {
            maxId = max(maxId, item.postId)
            guard !item.isPinned else { continue }
            if let old = byId[item.postId], old.comments >= item.comments, old.views >= item.views { continue }
            byId[item.postId] = item
        }
        let cutoff = range.hours.map { now.addingTimeInterval(-$0 * 3600) }
        let scored = byId.values
            .filter { item in
                guard let cutoff, let date = item.lastActiveISO.flatMap(TimeText.date) else { return true }
                return date >= cutoff
            }
            .map { (item: $0, score: score($0, maxPostId: maxId, range: range, now: now)) }
        return scored
            .sorted { ($0.score, $0.item.comments, $0.item.postId) > ($1.score, $1.item.comments, $1.item.postId) }
            .map(\.item)
    }
}

enum LotteryStatus: String, CaseIterable, Identifiable, Sendable {
    case active, ended, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .active: "进行中"
        case .ended: "已结束"
        case .all: "全部"
        }
    }
}

@MainActor
enum Lottery {
    private static let notTool = "聚合|功能|模块|版块|板块|分类|专区|频道|列表|过滤|筛选|屏蔽|监控|提醒|通知|推送|助手|插件|工具|脚本|程序|系统|算法|机制|规则|页面|入口|视图|统计|记录|查询|历史|源码|代码|项目|网站|接口|机器人|链接|概率|中奖|体验|样式|逻辑|正则|bot|api|hub"
    private static let notDrawTool = "工具|脚本|规则|机制|算法|系统|接口|源码|机器人|页面|监控|提醒|通知|查询|统计|记录|api|bot"

    /// 讨论抽奖本身（怎么抽、吐槽、屏蔽……）
    static let discussion = #"(?:哪里开奖|怎么(?:抽奖|开奖)|如何(?:抽奖|开奖)|抽奖链接怎么|抽不到|中奖率|自动(?:参与|回复|抢)?抽奖|(?:为什么|请问|求助|吐槽|屏蔽|过滤|隐藏|反感|禁止).{0,8}(?:抽奖|开奖)|(?:抽奖|开奖).{0,6}(?:怎么|黑幕|骗局|泛滥|吐槽|建议|bug)|不出了\s*抽奖见新帖)"#
    /// 明确在抽奖 / 送东西
    static let explicit = #"(?:抽个|抽台|抽点|抽一台|抽几台|抽\d+\s*[台个份枚颗张套名]|送\d+\s*[台个份枚张]|免费送|免费抽|福利抽|福利贴|福利帖|回帖抽|评论抽|楼层抽|抽奖(?:送|活动|啦|了)|(?:顺便|顺手|来波|搞个|搞波|发波|办个)抽奖|已开奖|开奖(?:啦|了|完毕)|(?:黑五|周年|节点|鸡腿|迎新|国庆|新年|春节|圣诞|元旦)抽奖)"#
    /// 括号标签：【福利】【抽奖】……
    static let bracketTag = #"[\[【(（「『]\s*(?:[^\]】)）」』]{0,12})?(?:抽奖(?!"# + notTool + #")|开奖(?!"# + notDrawTool
        + #")|福利|送鸡|送号|送福利|白嫖|免费送|抽个|抽台|抽点|抽\d+|赠送|已开奖)(?:[^\]】)）」』]{0,12})?[\]】)）」』]"#
    /// 脚本 / 插件类帖子（讲抽奖功能，不是抽奖）
    static let toolPost = #"(?:油猴|脚本|主题|插件|扩展|客户端|工具箱|userscript|tampermonkey|violentmonkey|开源|重构)"#
    static let mention = #"(?:抽奖(?!"# + notTool + #")|开奖(?!"# + notDrawTool + #"))"#
    static let endedPattern = #"(?:已开奖|已结束|已抽完|已送完|已领完|已发奖|已失效|已过期|开奖完毕|抽奖结束|已兑奖|已领走|已出完)"#

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isLottery(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !matches(t, discussion) else { return false }
        if matches(t, explicit) || matches(t, bracketTag) { return true }
        if matches(t, toolPost) { return false }
        return matches(t, mention)
    }

    static func isEnded(_ item: FeedItem) -> Bool {
        item.isLocked == true || matches(item.title, endedPattern)
    }

    /// 合并搜索页和全站页：跳过置顶和非抽奖标题，去重取回复数大的；按发布（帖子 id）或最后活跃排序
    static func merge(_ pages: [[FeedItem]], sort: FeedSort) -> [FeedItem] {
        var byId: [Int: FeedItem] = [:]
        for item in pages.joined() where !item.isPinned && isLottery(item.title) {
            if let old = byId[item.postId], old.comments >= item.comments { continue }
            byId[item.postId] = item
        }
        let items = Array(byId.values)
        switch sort {
        case .postTime:
            return items.sorted { $0.postId > $1.postId }
        case .reply:
            let time: (FeedItem) -> Date = { $0.lastActiveISO.flatMap(TimeText.date) ?? .distantPast }
            return items.sorted { (time($0), $0.postId) > (time($1), $1.postId) }
        }
    }
}
