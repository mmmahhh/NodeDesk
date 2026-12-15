import Foundation

/// 社区广场：管理记录、合作商家、友站、找人（全部只读）

enum LinkPage: String, Sendable {
    case providers, friends
    var path: String { "/\(rawValue)" }
}

struct SiteLink: Decodable, Sendable, Hashable, Identifiable {
    let name: String
    let href: String
    let uid: Int?
    var id: String { href + name }
}

struct RulingRecord: Sendable, Hashable, Identifiable {
    let id: Int
    let targetUid: Int
    let targetName: String
    let adminUid: Int
    let adminName: String
    let postId: Int
    let floor: Int
    let request: String
    let createdAt: String?
}

struct RulingPage: Sendable {
    let records: [RulingRecord]
    let totalPages: Int
}

extension SiteClient {
    static let linkTTL: TimeInterval = 120
    static let rulingPageSize = 20
    static let rulingMaxPages = 100
    static let findNameLimit = 32

    func rulings(page: Int) async throws -> RulingPage {
        guard page >= 1 else { throw SiteError.badPath }
        let o = try await lenientGET("/api/admin/ruling/page-\(page)")
        return Self.parseRulings(o)
    }

    func links(_ kind: LinkPage, force: Bool = false) async throws -> [SiteLink] {
        try await cache.value("links:\(kind.rawValue)", ttl: Self.linkTTL, force: force) { [transport] in
            let raw = try await transport.http(kind.path, method: "GET", body: nil, headers: [:])
            return try await transport.parseLinks(raw.text, kind: kind)
        }
    }

    func findUsers(name: String) async throws -> [FanMember] {
        guard let path = Self.findPath(name) else { return [] }
        return Self.parseFans(try await lenientGET(path))
    }

    /// 用户名去空白、最多 32 字，整段百分号编码（不让 / ? # 混进路径）
    static func findPath(_ name: String) -> String? {
        let t = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(findNameLimit))
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        // "." / ".." 编码后也会被 URL 规范化成上一级路径
        guard !t.isEmpty, t != ".", t != "..", let encoded = t.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return "/api/account/find/\(encoded)"
    }

    static let rulingNameLimit = 64
    static let rulingMaxFloor = 100_000

    /// 官方和第三方索引共用：当不可信输入，截断名字、按 id 去重；编号不在 1…Int32.max 当 0（界面不给跳转）。
    /// request 原样保留（是 JSON，截断就解析不了），显示时由 Ruling.actions 截断每个标签
    static func parseRulingRecords(_ rows: [Any]) -> [RulingRecord] {
        var seen = Set<Int>()
        func id(_ value: Any?) -> Int { looseInt(value).flatMap { (1...Int(Int32.max)).contains($0) ? $0 : nil } ?? 0 }
        func name(_ value: Any?, uid: Int) -> String {
            looseString(value).map { String($0.prefix(rulingNameLimit)) }.flatMap { $0.isEmpty ? nil : $0 } ?? "UID \(uid)"
        }
        return rows.compactMap { row in
            guard let r = row as? [String: Any] else { return nil }
            let recordId = id(r["id"])
            guard recordId > 0, seen.insert(recordId).inserted else { return nil }
            let targetUid = id(r["target_member_id"]), adminUid = id(r["admin_member_id"])
            return RulingRecord(
                id: recordId,
                targetUid: targetUid,
                targetName: name(r["target_member_name"], uid: targetUid),
                adminUid: adminUid,
                adminName: name(r["admin_member_name"], uid: adminUid),
                postId: id(r["post_id"]),
                floor: looseInt(r["floor_index"]).flatMap { (0...rulingMaxFloor).contains($0) ? $0 : nil } ?? 0,
                request: requestText(r["request"]),
                createdAt: looseString(r["created_at"]).map { String($0.prefix(40)) })
        }
    }

    static func parseRulings(_ o: [String: Any]) -> RulingPage {
        let records = parseRulingRecords((o["data"] as? [Any]) ?? [])
        // 先夹住再算，站点给个超大 total 也不会溢出
        let total = min(max(0, looseInt(o["total"]) ?? records.count), rulingMaxPages * rulingPageSize)
        let pages = max(1, (total + rulingPageSize - 1) / rulingPageSize)
        return RulingPage(records: records, totalPages: pages)
    }

    /// request 一般是 JSON 字符串，偶尔直接是对象
    private static func requestText(_ value: Any?) -> String {
        if let s = value as? String { return s }
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 把管理记录的 request 翻成一组标签（照脚本的 Wl）
@MainActor
enum Ruling {
    static let labelLimit = 200

    static func actions(_ request: String, categoryName: (String) -> String) -> [String] {
        parse(request, categoryName: categoryName).map { $0.count > labelLimit ? String($0.prefix(labelLimit)) + "…" : $0 }
    }

    private static func parse(_ request: String, categoryName: (String) -> String) -> [String] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any] else {
            return request.isEmpty ? [] : [request]
        }
        let int = SiteClient.looseInt, str = SiteClient.looseString
        var out: [String] = []
        if let coin = o["coin"] as? [String: Any] {
            let reason = str(coin["reason"]).flatMap { $0.isEmpty ? nil : $0 } ?? "违规"
            let diff = int(coin["coin_diff"]) ?? 0
            out.append(diff == 0 ? "因「\(reason)」" : "因「\(reason)」\(diff < 0 ? "被 " : "")\(signed(diff)) 鸡腿")
        }
        if let star = o["stardust"] as? [String: Any], let diff = int(star["stardust_diff"]) {
            out.append("\(signed(diff)) 星辰")
        }
        if let p = o["postSummary"] as? [String: Any] {
            if let title = str(p["title"]), !title.isEmpty { out.append("标题改为「\(title)」") }
            if let cat = str(p["category"]), !cat.isEmpty { out.append("移动至「\(categoryName(cat))」版块") }
            if let rank = int(p["rank"]) { out.append("阅读权限改为 Lv\(rank)") }
            if let locked = flag(p["locked"]) { out.append(locked ? "锁定帖子" : "解锁帖子") }
            if let award = flag(p["award"]) { out.append(award ? "设为推荐阅读" : "取消推荐阅读") }
        }
        if let hide = o["hideComment"] as? [String: Any] {
            let all = ((o["target"] as? [String: Any]).flatMap { int($0["uid"]) } ?? 0) > 0 ? "全部" : ""
            out.append(flag(hide["status"]) == true ? "隐藏\(all)内容" : "取消隐藏\(all)内容")
        }
        if let pin = o["pinComment"] as? [String: Any] {
            out.append(flag(pin["status"]) == true ? "置顶评论" : "取消置顶评论")
        }
        if let suspend = o["suspend"] as? [String: Any] {
            out.append(flag(suspend["status"]) == true ? "禁言 \(str(suspend["value"]) ?? "") 天" : "取消禁言")
        }
        return out.isEmpty ? [request] : out
    }

    /// 处罚类标签标红
    static func isWarning(_ action: String) -> Bool {
        ["禁言", "隐藏", "锁定"].contains(where: action.contains) || action.range(of: #"-\s*\d"#, options: .regularExpression) != nil
    }

    private static func signed(_ n: Int) -> String { n < 0 ? "\(n)" : "+\(n)" }

    /// status / locked 可能是 true/false 或 1/0
    private static func flag(_ value: Any?) -> Bool? {
        switch value {
        case let n as NSNumber: n.boolValue
        case let s as String: ["1", "true"].contains(s.lowercased()) ? true : ["0", "false"].contains(s.lowercased()) ? false : nil
        default: nil
        }
    }
}
