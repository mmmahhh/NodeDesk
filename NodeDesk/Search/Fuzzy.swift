import Foundation

/// 模糊匹配：直接包含 > 拼音首字母包含（bwg → 搬瓦工）> 按顺序的子序列
@MainActor
enum Fuzzy {
    struct Field {
        let text: String
        var weight: Double = 1
    }

    static let containsScore = 100.0
    static let initialsScore = 70.0
    static let subsequenceScore = 30.0
    /// 太短的词按子序列匹配几乎什么都能中，只做包含 / 首字母匹配
    static let subsequenceMinLength = 3

    private static var initialsCache: [String: String] = [:]
    private static let cacheLimit = 2000

    /// 最高分的字段得分；都不匹配返回 nil
    static func score(_ query: String, _ fields: [Field]) -> Double? {
        let q = query.lowercased().filter { !$0.isWhitespace }
        guard !q.isEmpty else { return nil }
        return fields.compactMap { field in fieldScore(q, field.text).map { $0 * field.weight } }.max()
    }

    static func score(_ query: String, _ text: String) -> Double? { score(query, [Field(text: text)]) }

    private static func fieldScore(_ q: String, _ text: String) -> Double? {
        let t = text.lowercased()
        if t.filter({ !$0.isWhitespace }).contains(q) { return containsScore }
        if initials(t).contains(q) { return initialsScore }
        if q.count >= subsequenceMinLength, isSubsequence(q, of: t) { return subsequenceScore }
        return nil
    }

    /// 汉字取拼音首字母，其他字母数字原样保留，去掉空白和标点
    static func initials(_ text: String) -> String {
        if let hit = initialsCache[text] { return hit }
        var out = ""
        for ch in text {
            if ch.isLetter || ch.isNumber, ch.isASCII {
                out.append(Character(ch.lowercased()))
            } else if let first = pinyin(ch).first {
                out.append(first)
            }
        }
        if initialsCache.count >= cacheLimit { initialsCache.removeAll() }
        initialsCache[text] = out
        return out
    }

    private static func pinyin(_ ch: Character) -> String {
        guard ch.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return "" }
        let s = NSMutableString(string: String(ch))
        CFStringTransform(s, nil, kCFStringTransformToLatin, false)
        CFStringTransform(s, nil, kCFStringTransformStripDiacritics, false)
        return (s as String).lowercased().filter(\.isLetter)
    }

    private static func isSubsequence(_ q: String, of t: String) -> Bool {
        var it = t.makeIterator()
        return q.allSatisfy { c in
            while let x = it.next() { if x == c { return true } }
            return false
        }
    }
}
