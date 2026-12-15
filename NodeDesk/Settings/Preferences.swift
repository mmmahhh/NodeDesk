import Foundation

/// 关键词屏蔽规则
struct FilterRule: Codable, Hashable, Identifiable, Sendable {
    enum Field: String, Codable, CaseIterable, Identifiable, Sendable {
        case title, author
        var id: String { rawValue }
        var title: String { self == .title ? "匹配标题" : "匹配作者" }
    }

    let text: String
    let field: Field
    let isRegex: Bool
    var id: String { "\(field.rawValue):\(isRegex ? "re" : "kw"):\(text)" }
}

enum ReaderTextSize: String, CaseIterable, Identifiable, Sendable {
    case compact, standard, large, xlarge
    var id: String { rawValue }
    var title: String {
        switch self {
        case .compact: "紧凑"
        case .standard: "标准"
        case .large: "偏大"
        case .xlarge: "超大"
        }
    }
}

enum ImageInsertFormat: String, CaseIterable, Identifiable, Sendable {
    case markdown, url
    var id: String { rawValue }
    var title: String { self == .markdown ? "Markdown 图片" : "纯图片直链" }

    func text(for url: URL) -> String {
        self == .markdown ? "![image](\(url.absoluteString))" : url.absoluteString
    }
}

enum ExportScope: String, CaseIterable, Identifiable, Sendable {
    case main, opOnly, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .main: "仅主帖"
        case .opOnly: "主帖 + 楼主"
        case .all: "完整讨论"
        }
    }
}

/// 本机偏好（UserDefaults）。列表过滤、阅读页、导出、自动签到读这里
@MainActor
final class Preferences: ObservableObject {
    nonisolated static let maxRules = 200
    nonisolated static let maxRuleLength = 200
    nonisolated static let maxBlockedUsers = 500
    nonisolated static let maxUserNameLength = 64

    enum RuleError: Error, Equatable, LocalizedError {
        case empty, tooLong, duplicate, badRegex, tooSlow, full
        var errorDescription: String? {
            switch self {
            case .empty: "请输入关键词"
            case .tooLong: "最多 \(Preferences.maxRuleLength) 个字"
            case .duplicate: "已经有这条了"
            case .badRegex: "正则表达式写得不对"
            case .tooSlow: "这条正则匹配太慢，换个写法"
            case .full: "条目已达上限"
            }
        }
    }

    private enum Key {
        static let rules = "filterRules"
        static let blockedUsers = "blockedUsers"
        static let hidePromotion = "hidePromotionInAll"
        static let textSize = "readerTextSize"
        static let foldCode = "readerFoldLongCode"
        static let extendedLevel = "extendedLevel"
        static let imageFormat = "imageInsertFormat"
        static let exportScope = "exportScope"
        static let autoCheckIn = "autoCheckIn"
    }

    private let defaults: UserDefaults
    /// 容易触发回溯爆炸的样本
    private static let slowSamples = [String(repeating: "a", count: 2000) + "!", String(repeating: "【出】 ", count: 300) + "x"]

    @Published private(set) var rules: [FilterRule]
    @Published private(set) var blockedUsers: [String]
    @Published var hidePromotion: Bool { didSet { defaults.set(hidePromotion, forKey: Key.hidePromotion) } }
    @Published var textSize: ReaderTextSize { didSet { defaults.set(textSize.rawValue, forKey: Key.textSize) } }
    @Published var foldLongCode: Bool { didSet { defaults.set(foldLongCode, forKey: Key.foldCode) } }
    @Published var extendedLevel: Bool { didSet { defaults.set(extendedLevel, forKey: Key.extendedLevel) } }
    @Published var imageFormat: ImageInsertFormat { didSet { defaults.set(imageFormat.rawValue, forKey: Key.imageFormat) } }
    @Published var exportScope: ExportScope { didSet { defaults.set(exportScope.rawValue, forKey: Key.exportScope) } }
    @Published var autoCheckIn: Bool { didSet { defaults.set(autoCheckIn, forKey: Key.autoCheckIn) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = defaults.data(forKey: Key.rules).flatMap { try? JSONDecoder().decode([FilterRule].self, from: $0) } ?? []
        blockedUsers = defaults.stringArray(forKey: Key.blockedUsers) ?? []
        hidePromotion = defaults.object(forKey: Key.hidePromotion) as? Bool ?? false
        textSize = defaults.string(forKey: Key.textSize).flatMap(ReaderTextSize.init) ?? .standard
        foldLongCode = defaults.object(forKey: Key.foldCode) as? Bool ?? true
        extendedLevel = defaults.object(forKey: Key.extendedLevel) as? Bool ?? true
        imageFormat = defaults.string(forKey: Key.imageFormat).flatMap(ImageInsertFormat.init) ?? .markdown
        exportScope = defaults.string(forKey: Key.exportScope).flatMap(ExportScope.init) ?? .opOnly
        autoCheckIn = defaults.object(forKey: Key.autoCheckIn) as? Bool ?? false
    }

    // MARK: 屏蔽规则

    func addRule(_ text: String, field: FilterRule.Field, isRegex: Bool) throws(RuleError) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw .empty }
        guard t.count <= Self.maxRuleLength else { throw .tooLong }
        guard rules.count < Self.maxRules else { throw .full }
        if isRegex {
            guard let regex = try? NSRegularExpression(pattern: t, options: .caseInsensitive) else { throw .badRegex }
            // 试跑几段样本，太慢的直接拒绝
            guard Self.slowSamples.allSatisfy({ ContentFilter.match(regex, $0) != nil }) else { throw .tooSlow }
        }
        let rule = FilterRule(text: t, field: field, isRegex: isRegex)
        guard !rules.contains(rule) else { throw .duplicate }
        rules.append(rule)
        saveFilters()
    }

    func removeRule(_ rule: FilterRule) {
        rules.removeAll { $0 == rule }
        saveFilters()
    }

    func blockUser(_ name: String) throws(RuleError) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw .empty }
        guard n.count <= Self.maxUserNameLength else { throw .tooLong }
        guard blockedUsers.count < Self.maxBlockedUsers else { throw .full }
        guard !blockedUsers.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) else { throw .duplicate }
        blockedUsers.append(n)
        saveFilters()
    }

    func unblockUser(_ name: String) {
        blockedUsers.removeAll { $0 == name }
        saveFilters()
    }

    /// 恢复默认：只重置显示类偏好，不动屏蔽列表和历史
    func resetDisplay() {
        hidePromotion = false
        textSize = .standard
        foldLongCode = true
        extendedLevel = true
        imageFormat = .markdown
        exportScope = .opOnly
        autoCheckIn = false
    }

    private func saveFilters() {
        defaults.set(try? JSONEncoder().encode(rules), forKey: Key.rules)
        defaults.set(blockedUsers, forKey: Key.blockedUsers)
    }
}

/// 屏蔽匹配（规则已编译）。结果按 (标题, 作者) 缓存；规则变了整个换新的
@MainActor
final class ContentFilter {
    /// 单条正则单次匹配的时间上限；超过按不命中处理并停用这条规则（防病态正则卡住列表）
    nonisolated static let regexBudget: TimeInterval = 0.005
    /// 一条帖子所有正则加起来的上限；超过就不再试剩下的规则（这条按不命中算，不缓存）
    /// shortcut: 在主线程同步匹配，靠单条 5ms + 单帖 20ms 上限兜底；规则多到常撞上限时再挪到后台算
    nonisolated static let itemBudget: TimeInterval = 0.02

    private let keywords: [(field: FilterRule.Field, text: String)]
    private var regexes: [(rule: FilterRule, regex: NSRegularExpression)]
    private let users: Set<String>
    private var cache: [String: Bool] = [:]
    /// 因为太慢被停用的规则（本次运行内）
    private(set) var slowRules: Set<FilterRule> = []

    init(rules: [FilterRule], blockedUsers: [String]) {
        keywords = rules.filter { !$0.isRegex }.map { ($0.field, $0.text.lowercased()) }
        // 存进来的规则添加时已校验；坏数据（手改 defaults）编译失败就跳过
        regexes = rules.filter(\.isRegex).compactMap { r in
            (try? NSRegularExpression(pattern: r.text, options: .caseInsensitive)).map { (r, $0) }
        }
        users = Set(blockedUsers.map { $0.lowercased() })
    }

    var isEmpty: Bool { keywords.isEmpty && regexes.isEmpty && users.isEmpty }

    func isBlocked(user name: String) -> Bool { users.contains(name.lowercased()) }

    /// 标题或作者命中关键词，或作者被屏蔽
    func hides(title: String, author: String) -> Bool {
        let key = title + "\u{1}" + author
        if let hit = cache[key] { return hit }
        let (hit, complete) = compute(title: title, author: author)
        if cache.count > 5000 { cache.removeAll() }
        if complete { cache[key] = hit }
        return hit
    }

    /// complete = false：撞上单帖时间上限，没试完所有规则
    private func compute(title: String, author: String) -> (hit: Bool, complete: Bool) {
        if isBlocked(user: author) { return (true, true) }
        func value(_ f: FilterRule.Field) -> String { f == .title ? title : author }
        if keywords.contains(where: { value($0.field).lowercased().contains($0.text) }) { return (true, true) }
        let deadline = Date().addingTimeInterval(Self.itemBudget)
        for (rule, regex) in regexes where !slowRules.contains(rule) {
            guard Date() < deadline else { return (false, false) }
            switch Self.match(regex, value(rule.field)) {
            case true?: return (true, true)
            case false?: continue
            case nil:
                // 停用后旧的命中结果作废，否则过滤结果取决于先查了哪些标题
                slowRules.insert(rule)
                cache.removeAll()
            }
        }
        return (false, true)
    }

    /// 有时间上限的匹配：命中 true、不命中 false、超时 nil
    nonisolated static func match(_ regex: NSRegularExpression, _ s: String, budget: TimeInterval = regexBudget) -> Bool? {
        let deadline = Date().addingTimeInterval(budget)
        var found = false, timedOut = false
        regex.enumerateMatches(in: s, options: .reportProgress, range: NSRange(s.startIndex..., in: s)) { result, _, stop in
            if result != nil {
                found = true
                stop.pointee = true
            } else if Date() > deadline {
                timedOut = true
                stop.pointee = true
            }
        }
        return timedOut ? nil : found
    }
}
