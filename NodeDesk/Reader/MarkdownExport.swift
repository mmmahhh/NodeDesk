import Foundation

/// 帖子 → Markdown 文本（纯函数）
enum MarkdownExport {
    /// shortcut: 超过 100 页只导出前 100 页（文件开头注明），真有需要再分批
    static let maxPages = 100

    static func document(title: String, postId: Int, category: String, op: PostPage.Op, comments: [Comment],
                         scope: ExportScope, truncated: Bool, now: Date) -> String {
        let picked = select(comments, scope: scope, opUid: op.uid)
        var out = "# \(title)\n\n"
        out += "> 来源：https://www.nodeseek.com/post-\(postId)-1 · 版块：\(category) · 楼主：\(op.name) · 导出于 \(stamp(now))\n"
        if truncated { out += ">\n> 帖子超过 \(maxPages) 页，只导出了前 \(maxPages) 页。\n" }
        for c in picked {
            out += "\n## #\(c.floor) \(c.poster.name)\(c.poster.uid == op.uid ? "（楼主）" : "") · \(time(c))\n\n"
            out += body(c) + "\n"
        }
        return out
    }

    /// 范围：仅主楼 / 主楼 + 楼主的回复 / 全部；按楼层排序
    static func select(_ comments: [Comment], scope: ExportScope, opUid: Int) -> [Comment] {
        let sorted = comments.sorted { $0.floor < $1.floor }
        switch scope {
        case .main: return sorted.filter { $0.floor == 0 }
        case .opOnly: return sorted.filter { $0.floor == 0 || $0.poster.uid == opUid }
        case .all: return sorted
        }
    }

    static func body(_ c: Comment) -> String {
        if c.blocked { return "*该评论已被屏蔽*" }
        // 只用裁剪结果判空；正文保留开头缩进（缩进代码块）
        let isEmpty = c.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return stripANSI(isEmpty ? plainText(html: c.html) : c.markdown.trimmingCharacters(in: .newlines))
    }

    /// 终端报告里的 ANSI 颜色码
    static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: #"\u001B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
    }

    /// markdown 字段为空时的退路：去标签，段落 / 换行保留
    static func plainText(html: String) -> String {
        var s = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"</(p|div|li|pre|blockquote|h[1-6])>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (entity, ch) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: ch)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 文件名：去掉路径和非法字符，最多 80 字；空了用 post-<id>
    static func fileName(title: String, postId: Int) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = String(title.unicodeScalars.map { bad.contains($0) ? " " : Character($0) })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = String(cleaned.prefix(80))
        return (base.isEmpty ? "post-\(postId)" : base) + ".md"
    }

    private static func time(_ c: Comment) -> String {
        let fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let iso = c.createdISO, let date = fraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else {
            return c.createdText
        }
        return stamp(date)
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

/// 导出：从第 1 页起按顺序读完需要的页，全部成功才写文件。绑定会话，换会话取消
@MainActor
final class ExportModel: ObservableObject {
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published var message: String?

    private let source: PostSource
    /// 由 AppModel 设置：当前会话代次
    var sessionProvider: () -> Int = { 0 }
    private var task: Task<Void, Never>?
    private var token = 0

    init(source: PostSource) {
        self.source = source
    }

    var isExporting: Bool { progress != nil }

    /// write：拿到文本后写文件（测试里替换）
    func export(postId: Int, scope: ExportScope, to url: URL, now: @escaping () -> Date = Date.init,
                write: @escaping (String, URL) throws -> Void = { try $0.write(to: $1, atomically: true, encoding: .utf8) }) {
        cancel()
        token += 1
        let token = token, session = sessionProvider()
        progress = (0, 1)
        message = nil
        task = Task {
            defer { if token == self.token { self.progress = nil; self.task = nil } }
            let isCurrent = { @MainActor in token == self.token && !Task.isCancelled && session == self.sessionProvider() }
            do {
                let first = try await source.post(id: postId, page: 1, force: false)
                guard isCurrent() else { return }
                guard first.page == 1, first.comments.contains(where: { $0.floor == 0 }) else { throw SiteError.structureChanged }
                let needed = scope == .main ? 1 : min(max(first.pageCount, 1), MarkdownExport.maxPages)
                var all = first.comments
                progress = (1, needed)
                if needed > 1 {
                    for page in 2...needed {
                        let result = try await source.post(id: postId, page: page, force: false)
                        guard isCurrent() else { return }
                        // 超出范围时站点可能返回别的页：不拼错页
                        guard result.page == page else { throw SiteError.structureChanged }
                        all += result.comments
                        progress = (page, needed)
                    }
                }
                var seen = Set<Int>()
                let unique = all.filter { seen.insert($0.commentId).inserted }
                let text = MarkdownExport.document(title: first.title, postId: postId,
                                                   category: first.categoryWord ?? first.category ?? "", op: first.op,
                                                   comments: unique, scope: scope,
                                                   truncated: scope != .main && first.pageCount > MarkdownExport.maxPages, now: now())
                guard isCurrent() else { return }
                try write(text, url)
                message = "已导出到 \(url.lastPathComponent)"
            } catch {
                guard isCurrent() else { return }
                // 写文件的错误原样显示，网络 / 站点错误按 SiteError 翻译
                let text = error is CocoaError ? error.localizedDescription : SiteError.from(error).localizedDescription
                message = "导出失败：\(text)"
            }
        }
    }

    func cancel() {
        token += 1
        task?.cancel()
        task = nil
        progress = nil
    }
}
