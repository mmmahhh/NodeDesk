import Foundation

/// 帖子 → 完整 HTML 文档（纯函数）。页面 JS 由 ReaderWebView 禁用，这里再加一道 CSP（R5）。
enum ReaderHTML {
    static let contentSecurityPolicy = "default-src 'none'; img-src https: data:; media-src https:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'"

    /// 从 app bundle 读取的 reader.css；读不到时为 nil，由 ReaderHTMLTests 断言非 nil。
    static let stylesheet: String? = Bundle.main.url(forResource: "reader", withExtension: "css")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    /// 阅读偏好
    struct Options {
        var textSize: ReaderTextSize = .standard
        var foldLongCode = false
        /// 被屏蔽的用户：楼层折叠（主楼不折叠）
        var isBlocked: (String) -> Bool = { _ in false }
        /// 帖子里投票的读取状态（ReaderHTML+Poll.swift）
        var polls: [Int: PollState] = [:]
    }

    /// 超过这么多行的代码块折叠
    static let longCodeLines = 18

    /// 发帖 / 回复预览：和阅读页同一套 head（CSP + 样式），正文放进 post-content
    static func page(body: String, dark: Bool, options: Options = Options()) -> String {
        """
        <!doctype html>
        <html lang="zh-CN" class="\(dark ? "dark" : "light") size-\(options.textSize.rawValue)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <style>
        \(stylesheet ?? "")
        </style>
        </head>
        <body class="preview">
        <article class="post-content">\(options.foldLongCode ? foldLongCode(body) : body)</article>
        </body>
        </html>
        """
    }

    static func document(_ doc: ReaderDocument, dark: Bool, opOnly: Bool, options: Options = Options()) -> String {
        let floors = opOnly ? doc.floors.filter(\.isOp) : doc.floors
        let op = doc.floors.first { $0.uid == doc.opUid }

        var out = """
        <!doctype html>
        <html lang="zh-CN" class="\(dark ? "dark" : "light") size-\(options.textSize.rawValue)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <style>
        \(stylesheet ?? "")
        </style>
        </head>
        <body>
        <header class="post-head">
        <div class="category">\(escape(doc.categoryName))</div>
        <h1>\(escape(doc.title))</h1>

        """
        if let op {
            out += "<div class=\"op-info\"><img class=\"avatar\" src=\"\(escape(op.avatarPath))\" alt=\"\">"
                + "<span class=\"name\">\(escape(op.name))</span> 发布于 \(escape(op.timeText))</div>\n"
        }
        out += "</header>\n"

        for f in floors {
            let html = pollCards(in: f.html, floor: f.floor, polls: options.polls)
            let body = options.foldLongCode ? foldLongCode(html) : html
            let isUserBlocked = f.floor != 0 && options.isBlocked(f.name)
            let content = isUserBlocked
                ? "<details class=\"blocked\"><summary>已屏蔽 \(escape(f.name)) 的回复（点开查看）</summary>\(body)</details>"
                : body
            out += """
            <section id="f\(f.floor)" class="floor\(f.floor == 0 ? " main" : "")">
            <div class="meta">
            <a class="user" href="nodedesk://user?floor=\(f.floor)"><img class="avatar" src="\(escape(f.avatarPath))" alt="">
            <span class="name">\(escape(f.name))</span></a>\(f.isOp ? "<span class=\"op-badge\">楼主</span>" : "")\(f.canVote && !isUserBlocked ? userTools(f) : "")
            <time>\(escape(f.timeText))</time>
            <span class="floor-no">#\(f.floor)</span>
            </div>
            <article class="post-content">\(content)</article>
            <div class="actions"><a class="act quote" href="nodedesk://quote?floor=\(f.floor)">引用</a><a class="act reply" href="nodedesk://reply?floor=\(f.floor)">回复</a>\(f.canVote ? voteLinks(f) : "")</div>
            </section>

            """
        }
        out += "</body>\n</html>\n"
        return out
    }

    /// 等级 · 注册天数徽标（取到才显示）和「管理记录」按钮；数字都是 Int，无注入面
    static func userTools(_ f: ReaderFloor) -> String {
        let parts = [f.rank.map { "<span class=\"lv\">Lv\($0)</span>" }, f.joinDays.map { "<span class=\"days\">\($0)天</span>" }]
            .compactMap { $0 }
        let badge = parts.isEmpty ? "" : "<span class=\"lv-badge\">\(parts.joined())</span>"
        return badge + "<a class=\"ruling-link\" href=\"nodedesk://ruling?floor=\(f.floor)\">管理记录</a>"
    }

    /// 已赞 / 已投喂的显示成高亮文字，进行中显示省略号，都不可点
    static func voteLinks(_ f: ReaderFloor) -> String {
        func item(_ host: String, _ kind: String, _ label: String, count: Int, done: Bool, pending: Bool) -> String {
            let text = "\(label) \(count)"
            if done { return "<span class=\"vote \(kind) on\">\(text)</span>" }
            if pending { return "<span class=\"vote \(kind)\">\(label) …</span>" }
            return "<a class=\"vote \(kind)\" href=\"nodedesk://\(host)?floor=\(f.floor)\">\(text)</a>"
        }
        return "<span class=\"spacer\"></span>"
            + item("upvote", "up", "赞", count: f.upvotes, done: f.upvoted, pending: f.upvotePending)
            + item("like", "like", "鸡腿", count: f.likes, done: f.liked, pending: f.likePending)
    }

    /// 超长 <pre> 包进 <details>（阅读页禁用 JS，details 原生可展开）。只包裹，不动里面的内容
    static func foldLongCode(_ html: String) -> String {
        guard html.contains("<pre") else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in preRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let block = ns.substring(with: m.range)
            // 只数代码文字的行：去掉标签，忽略结尾的换行
            var code = Substring(block.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            while code.hasSuffix("\n") { code = code.dropLast() }
            let lines = code.components(separatedBy: "\n").count
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += lines > longCodeLines
                ? "<details class=\"code-fold\"><summary>代码 · \(lines) 行（点开）</summary>\(block)</details>"
                : block
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static let preRegex = try! NSRegularExpression(pattern: #"<pre\b[^>]*>[\s\S]*?</pre>"#, options: .caseInsensitive)

    /// 文本和属性值转义：& < > " '
    static func escape(_ s: String) -> String {
        // 按 Unicode scalar 逐个转义：按 Character 走时 U+0600 之类会和后面的 < 或 " 并成一个字素，躲过转义
        var r = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": r.append(contentsOf: "&amp;".unicodeScalars)
            case "<": r.append(contentsOf: "&lt;".unicodeScalars)
            case ">": r.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": r.append(contentsOf: "&quot;".unicodeScalars)
            case "'": r.append(contentsOf: "&#39;".unicodeScalars)
            default: r.append(scalar)
            }
        }
        return String(r)
    }
}
