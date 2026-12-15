import Foundation

/// 帖子里的投票卡片。nodedesk.js 把站点的投票链接换成占位 `<span class="nd-poll-N">…</span>`（原文里的 nd- 类名和注释已被清掉，占位伪造不了）。
extension ReaderHTML {
    private static let pollMarker = try! NSRegularExpression(pattern: #"<span class="nd-poll-(\d{1,16})">[^<]*</span>"#)

    /// 正文里的投票 id，按出现顺序去重
    static func pollIds(in html: String) -> [Int] {
        var seen = Set<Int>()
        return pollMarker.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: html), let id = Int(html[r]), id > 0, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// 把占位换成卡片（全用 span + CSS 块级显示：占位常在 <p> 里，div / ul 会让解析器提前结束段落）；没有状态的（超出每页上限）保持原来的纯文字
    static func pollCards(in html: String, floor: Int, polls: [Int: PollState]) -> String {
        guard html.contains("nd-poll-") else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in pollMarker.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let id = Int(ns.substring(with: m.range(at: 1))) ?? 0
            out += polls[id].map { pollCard(id: id, state: $0, floor: floor) } ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func pollCard(id: Int, state: PollState, floor: Int) -> String {
        let web = "<a class=\"nd-poll-web\" href=\"nodedesk://webpoll?floor=\(floor)\">"
        switch state {
        case .loading:
            return "<span class=\"nd-poll\"><span class=\"nd-poll-head\"><strong>📊 投票 #\(id)</strong></span>"
                + "<span class=\"nd-poll-note\">加载中…</span>"
                + "<span class=\"nd-poll-foot\">\(web)在网页中查看和投票</a></span></span>"
        case .failed(let message):
            return "<span class=\"nd-poll\"><span class=\"nd-poll-head\"><strong>📊 投票 #\(id)</strong></span>"
                + "<span class=\"nd-poll-note\">\(escape(message))</span>"
                + "<span class=\"nd-poll-foot\">\(web)在网页中查看和投票</a></span></span>"
        case .loaded(let p):
            let tags = [p.multiple ? "多选" : "单选", p.isPublic ? "公开" : "匿名"] + (p.locked ? ["已锁定"] : [])
            var out = "<span class=\"nd-poll\"><span class=\"nd-poll-head\"><strong>📊 \(escape(p.title))</strong>"
                + "<span class=\"nd-poll-tags\">\(tags.joined(separator: " · "))</span></span><span class=\"nd-poll-items\">"
            for item in p.items {
                out += "<span class=\"nd-poll-item\(item.voted ? " voted" : "")\"><span class=\"nd-poll-row\"><span class=\"text\">"
                    + "\(item.voted ? "✓ " : "")\(escape(item.text))</span>"
                if p.hasVoted {
                    let pct = p.percent(item)
                    out += "<span class=\"count\">\(item.count) · \(pct)%</span></span>"
                        + "<span class=\"nd-poll-bar\"><span style=\"width:\(pct)%\"></span></span></span>"
                } else {
                    out += "</span></span>"
                }
            }
            out += "</span><span class=\"nd-poll-foot\">"
            if p.hasVoted {
                out += "共 \(p.total) 票 · 已投票 · \(web)在网页中查看</a>"
            } else if p.locked {
                out += "投票已锁定 · \(web)在网页中查看</a>"
            } else {
                out += "<a class=\"nd-poll-vote\" href=\"nodedesk://pollvote?floor=\(floor)&amp;id=\(id)\">投票</a>"
                    + " · 投票后显示结果 · \(web)在网页中投票</a>"
            }
            return out + "</span></span>"
        }
    }
}
