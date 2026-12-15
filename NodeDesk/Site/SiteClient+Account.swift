import Foundation

/// 账户相关接口：签到、今日进度、鸡腿账簿、星辰流水、关注 / 粉丝。
/// 接口和字段取自 nodeseek-modern-board（youbilin，MIT），未在真实账号上全部核对过，所以读接口做宽松解析。

enum CheckInOutcome: Equatable, Sendable {
    case done(gain: Int?, current: Int?)
    case alreadyDone
}

struct TodayProgress: Equatable, Sendable {
    let postBonus: Int?
    let maxPostBonus: Int?
    let commentBonus: Int?
    let maxCommentBonus: Int?
    let freeLikeUsed: Int?
    let maxFreeLike: Int?
}

/// 鸡腿账簿 / 星辰流水的一行
struct LedgerEntry: Equatable, Sendable, Identifiable {
    let id: Int          // 在本页里的序号
    let delta: Int
    let balance: Int?
    let reason: String
    let createdAt: String?
}

struct FanMember: Equatable, Sendable, Identifiable {
    let uid: Int
    let name: String
    let rank: Int?
    let coin: Int?
    var id: Int { uid }
}

enum FanList: String, CaseIterable, Identifiable, Sendable {
    case follow = "我关注的"
    case fans = "我的粉丝"
    var id: String { rawValue }
    var path: String { self == .follow ? "/api/fans/follow" : "/api/fans/fans" }
}

/// 等级：升到 Lv 需要 100 × Lv² 鸡腿，站点官方最高 Lv6；extended 时按同一公式续算到 Lv20（和脚本一致）
struct LevelProgress: Equatable {
    static let maxLevel = 6
    static let extendedMaxLevel = 20

    let level: Int
    /// 下一级门槛；满级为 nil
    let nextThreshold: Int?
    /// 本级进度 0...1；满级为 1
    let fraction: Double

    static func threshold(_ level: Int) -> Int { 100 * level * level }

    init(coin: Int, extended: Bool = false) {
        let top = extended ? Self.extendedMaxLevel : Self.maxLevel
        var level = 0
        while level < top, Self.threshold(level + 1) <= coin { level += 1 }
        self.level = level
        guard level < top else {
            nextThreshold = nil
            fraction = 1
            return
        }
        let lower = Self.threshold(level), upper = Self.threshold(level + 1)
        nextThreshold = upper
        fraction = Double(max(coin - lower, 0)) / Double(upper - lower)
    }

    func remaining(coin: Int) -> Int? { nextThreshold.map { max($0 - coin, 0) } }
}

extension SiteClient {
    // MARK: - 签到（写）

    /// 只认明确的"已签到"提示；带"未 / 失败 / 错误"的不算（例如"今天尚未签到"），没有"签到"二字的去重提示也不算
    static func isAlreadyCheckedIn(_ message: String) -> Bool {
        guard message.range(of: "未|失败|错误", options: .regularExpression) == nil else { return false }
        return message.range(of: "已经?签到|重复签到", options: .regularExpression) != nil
    }

    /// random=true 随机鸡腿，false 固定 +5。写请求：不重试；成功或"已签到"都让自己的资料缓存失效
    func checkIn(random: Bool, uid: Int) async throws -> CheckInOutcome {
        guard uid > 0 else { throw SiteError.badPath }
        let raw: HTTPRaw
        do {
            raw = try await transport.http("/api/attendance?random=\(random)", method: "POST", body: nil,
                                           headers: ["csrf-token": Self.csrfToken()])
        } catch SiteError.network(let message) where Self.isAlreadyCheckedIn(message) {
            // 站点对重复签到可能回非 2xx + JSON（SiteBridge 已把 message 取出来）
            cache.invalidate(where: Self.invalidation(for: .checkIn(uid: uid)))
            return .alreadyDone
        }
        let object = try Self.jsonObject(raw.text)
        let outcome: CheckInOutcome
        if object["success"] as? Bool == true {
            outcome = .done(gain: Self.looseInt(object["gain"]), current: Self.looseInt(object["current"]))
        } else if let message = object["message"] as? String, Self.isAlreadyCheckedIn(message) {
            outcome = .alreadyDone
        } else {
            throw SiteError.network((object["message"] as? String) ?? "签到失败")
        }
        cache.invalidate(where: Self.invalidation(for: .checkIn(uid: uid)))
        return outcome
    }

    // MARK: - 读（不缓存：用户主动打开才请求，数据随时会变）

    func todayProgress() async throws -> TodayProgress {
        let o = try await lenientGET("/api/progress/today")
        return TodayProgress(postBonus: Self.looseInt(o["postBonusCount"]), maxPostBonus: Self.looseInt(o["maxPostBonusCount"]),
                             commentBonus: Self.looseInt(o["commentBonusCount"]),
                             maxCommentBonus: Self.looseInt(o["maxCommentBonusCount"]),
                             freeLikeUsed: Self.looseInt(o["freeLikeUsed"]), maxFreeLike: Self.looseInt(o["maxFreeLike"]))
    }

    /// 鸡腿账簿：data 是 [[变动, 余额, 原因, 时间]]，坏行跳过
    func credit(page: Int) async throws -> [LedgerEntry] {
        guard page >= 1 else { throw SiteError.badPath }
        return Self.parseCredit(try await lenientGET("/api/account/credit/page-\(page)"))
    }

    func stardust(uid: Int) async throws -> [LedgerEntry] {
        guard uid > 0 else { throw SiteError.badPath }
        return Self.parseStardust(try await lenientGET("/api/stardust/list?member_id=\(uid)"))
    }

    func fans(_ list: FanList) async throws -> [FanMember] {
        Self.parseFans(try await lenientGET(list.path))
    }

    // MARK: - 解析（纯函数，可单测）

    static func parseCredit(_ o: [String: Any]) -> [LedgerEntry] {
        let rows = o["data"] as? [Any] ?? []
        return rows.enumerated().compactMap { index, row in
            guard let r = row as? [Any], r.count >= 3, let delta = looseInt(r[0]) else { return nil }
            return LedgerEntry(id: index, delta: delta, balance: looseInt(r[1]), reason: looseString(r[2]) ?? "",
                               createdAt: r.count > 3 ? looseString(r[3]) : nil)
        }
    }

    static let stardustTypes = ["upvote": "点赞", "transfer": "转账", "system": "系统", "admin": "管理员",
                                "invite": "邀请", "reward": "奖励"]

    static func parseStardust(_ o: [String: Any]) -> [LedgerEntry] {
        let rows = firstArray(o, keys: ["records", "data", "list"])
        return rows.enumerated().compactMap { index, row in
            guard let r = row as? [String: Any],
                  let delta = firstInt(r, keys: ["diff", "amount", "change", "delta"]) else { return nil }
            let type = looseString(r["type"])
            let reason = firstString(r, keys: ["reason", "memo", "desc"]) ?? type.map { stardustTypes[$0] ?? $0 } ?? ""
            return LedgerEntry(id: index, delta: delta, balance: firstInt(r, keys: ["result", "balance"]), reason: reason,
                               createdAt: firstString(r, keys: ["created_at", "createdAt"]))
        }
    }

    static func parseFans(_ o: [String: Any]) -> [FanMember] {
        firstArray(o, keys: ["memberList", "data", "list"]).compactMap { row in
            guard let r = row as? [String: Any], let uid = looseInt(r["member_id"]), uid > 0 else { return nil }
            return FanMember(uid: uid, name: looseString(r["member_name"]) ?? "#\(uid)", rank: looseInt(r["rank"]),
                             coin: looseInt(r["coin"]))
        }
    }

    /// 这几个接口脚本不看 success：只有明确 success:false 才算失败，没有这个字段也放行
    static func decodeLenient(_ text: String) throws -> [String: Any] {
        let o = try jsonObject(text)
        if o["success"] as? Bool == false { throw SiteError.network((o["message"] as? String) ?? "操作失败") }
        return o
    }

    func lenientGET(_ path: String) async throws -> [String: Any] {
        let raw = try await transport.http(path, method: "GET", body: nil, headers: [:])
        return try Self.decodeLenient(raw.text)
    }

    private static func jsonObject(_ text: String) throws -> [String: Any] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw SiteError.structureChanged
        }
        return o
    }

    /// 数字可能是数字、字符串（"+5"、"12"）或带小数
    static func looseInt(_ value: Any?) -> Int? {
        switch value {
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID():
            return CFNumberIsFloatType(n) ? truncated(n.doubleValue) : n.intValue
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces)
            return Int(t) ?? Double(t).flatMap(truncated)
        default: return nil
        }
    }

    /// NaN、无穷、超出 Int 范围的返回 nil（直接 Int(Double) 会崩）
    private static func truncated(_ d: Double) -> Int? { Int(exactly: d.rounded(.towardZero)) }

    static func looseString(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    private static func firstArray(_ o: [String: Any], keys: [String]) -> [Any] {
        keys.lazy.compactMap { o[$0] as? [Any] }.first ?? []
    }

    private static func firstInt(_ o: [String: Any], keys: [String]) -> Int? {
        keys.lazy.compactMap { looseInt(o[$0]) }.first
    }

    private static func firstString(_ o: [String: Any], keys: [String]) -> String? {
        keys.lazy.compactMap { looseString(o[$0]) }.first { !$0.isEmpty }
    }
}
