import Foundation

/// 发帖 / 回复的本地预览：把 Markdown 转成 HTML。所有文字先转义，只输出自己生成的标签，
/// 链接和图片只放 http / https。
/// shortcut: 不支持表格、嵌套列表、内嵌 HTML、:::: tabs 分页和 ANSI 着色，以站点实际渲染为准；用户常用到时再补
enum MarkdownPreview {
    static func html(_ markdown: String) -> String {
        var out: [String] = []
        var paragraph: [String] = []
        var list: (ordered: Bool, items: [String])?
        var quote: [String]?
        var fence: [String]?

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            out.append("<p>" + paragraph.map(inline).joined(separator: "<br>") + "</p>")
            paragraph = []
        }
        func flushList() {
            guard let l = list else { return }
            let tag = l.ordered ? "ol" : "ul"
            out.append("<\(tag)>" + l.items.map { "<li>\(inline($0))</li>" }.joined() + "</\(tag)>")
            list = nil
        }
        func flushQuote() {
            guard let q = quote else { return }
            out.append("<blockquote>" + html(q.joined(separator: "\n")) + "</blockquote>")
            quote = nil
        }
        func flushAll() { flushParagraph(); flushList(); flushQuote() }

        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var code = fence {
                if line.hasPrefix("```") {
                    out.append("<pre><code>" + ReaderHTML.escape(code.joined(separator: "\n")) + "</code></pre>")
                    fence = nil
                } else {
                    code.append(raw)
                    fence = code
                }
                continue
            }
            if line.hasPrefix("```") { flushAll(); fence = []; continue }
            if line.hasPrefix(">") {
                flushParagraph(); flushList()
                quote = (quote ?? []) + [String(line.dropFirst()).trimmingCharacters(in: .whitespaces)]
                continue
            }
            flushQuote()
            if line.isEmpty { flushParagraph(); flushList(); continue }
            if let (level, text) = heading(line) {
                flushParagraph(); flushList()
                out.append("<h\(level)>\(inline(text))</h\(level)>")
                continue
            }
            if line.count >= 3, Set(line) == ["-"] || Set(line) == ["*"] {
                flushParagraph(); flushList()
                out.append("<hr>")
                continue
            }
            if let (ordered, text) = listItem(line) {
                flushParagraph()
                if list?.ordered != ordered { flushList() }
                list = (ordered, (list?.items ?? []) + [text])
                continue
            }
            flushList()
            paragraph.append(line)
        }
        if let code = fence { out.append("<pre><code>" + ReaderHTML.escape(code.joined(separator: "\n")) + "</code></pre>") }
        flushAll()
        return out.joined(separator: "\n")
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(line.dropFirst(hashes + 1)))
    }

    private static func listItem(_ line: String) -> (Bool, String)? {
        if let m = line.wholeMatch(of: /[-*+] (.+)/) { return (false, String(m.1)) }
        if let m = line.wholeMatch(of: /\d{1,9}[.)] (.+)/) { return (true, String(m.1)) }
        return nil
    }

    // MARK: - 行内

    /// 在原始文字上一次切出 `代码`、图片、链接，各自单独转义；强调和表情只处理普通文字片段，生成的标签不会再被解析
    static func inline(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let m = rest.firstMatch(of: /`([^`]+)`|!\[([^\]]*)\]\(([^\s)]+)\)|\[([^\[\]]+)\]\(([^\s)]+)\)|nsapp:\/\/vote\?id=([0-9]{1,9})/) {
            out += plain(String(rest[..<m.range.lowerBound]))
            if let id = m.6 {
                // 站点把这段文字渲染成投票；预览不联网，只放占位卡片
                out += "<span class=\"nd-poll\"><span class=\"nd-poll-head\"><strong>📊 投票 #\(id)</strong></span>"
                    + "<span class=\"nd-poll-note\">发布后在帖子里显示为投票</span></span>"
            } else if let code = m.1 {
                out += "<code>" + ReaderHTML.escape(String(code)) + "</code>"
            } else if let src = m.3 {
                // 阅读页 CSP 只允许 https 图片
                out += hasScheme(src, ["https"])
                    ? "<img src=\"\(ReaderHTML.escape(String(src)))\" alt=\"\(ReaderHTML.escape(String(m.2 ?? "")))\">"
                    : plain(String(m.0))
            } else if let label = m.4, let href = m.5 {
                out += hasScheme(href, ["http", "https"])
                    ? "<a href=\"\(ReaderHTML.escape(String(href)))\">\(plain(String(label)))</a>"
                    : plain(String(m.0))
            }
            rest = rest[m.range.upperBound...]
        }
        return out + plain(String(rest))
    }

    private static func hasScheme(_ url: Substring, _ schemes: [String]) -> Bool {
        let lower = url.lowercased()
        return schemes.contains { lower.hasPrefix($0 + "://") }
    }

    /// 普通文字：转义后加粗、删除线、斜体、表情（转义后的文字里没有标签和引号，不会拼出属性）
    private static func plain(_ text: String) -> String {
        var s = ReaderHTML.escape(text)
        s = s.replacing(/\*\*(.+?)\*\*/) { "<strong>\($0.1)</strong>" }
        s = s.replacing(/~~(.+?)~~/) { "<del>\($0.1)</del>" }
        // 不支持后行断言：把前面那个字符一起匹配再放回去
        s = s.replacing(/(^|[^\*\w])\*([^\*\s][^\*]*?)\*(?![\*\w])/) { "\($0.1)<em>\($0.2)</em>" }
        s = s.replacing(/:([a-z]+[0-9a-z_]*):/) { m in
            guard let url = sticker(String(m.1)) else { return String(m.0) }
            return "<img class=\"sticker\" src=\"\(ReaderHTML.escape(url.absoluteString))\" alt=\":\(m.1):\">"
        }
        return s
    }

    /// 只认打包的表情列表里有的短代码
    private static func sticker(_ code: String) -> URL? {
        for g in StickerGroup.all where code.hasPrefix(g.group) {
            let name = code.dropFirst(g.group.count)
            if let file = g.files.first(where: { ($0 as NSString).deletingPathExtension == name }) { return g.url(file) }
        }
        return nil
    }
}
