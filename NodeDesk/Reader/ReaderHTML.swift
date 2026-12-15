import Foundation

/// 帖子 → 完整 HTML 文档（纯函数）。页面 JS 由 ReaderWebView 禁用，这里再加一道 CSP（R5）。
enum ReaderHTML {
    static let contentSecurityPolicy = "default-src 'none'; img-src https: data:; media-src https:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'"

    /// 从 app bundle 读取的 reader.css；读不到时为 nil，由 ReaderHTMLTests 断言非 nil。
    static let stylesheet: String? = Bundle.main.url(forResource: "reader", withExtension: "css")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static func document(_ doc: ReaderDocument, dark: Bool, opOnly: Bool) -> String {
        let floors = opOnly ? doc.floors.filter(\.isOp) : doc.floors
        let op = doc.floors.first { $0.uid == doc.opUid }

        var out = """
        <!doctype html>
        <html lang="zh-CN" class="\(dark ? "dark" : "light")">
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
            out += """
            <section id="f\(f.floor)" class="floor\(f.floor == 0 ? " main" : "")">
            <div class="meta">
            <a class="user" href="nodedesk://user?floor=\(f.floor)"><img class="avatar" src="\(escape(f.avatarPath))" alt="">
            <span class="name">\(escape(f.name))</span></a>\(f.isOp ? "<span class=\"op-badge\">楼主</span>" : "")
            <time>\(escape(f.timeText))</time>
            <span class="floor-no">#\(f.floor)</span>
            </div>
            <article class="post-content">\(f.html)</article>
            <div class="actions"><a class="act quote" href="nodedesk://quote?floor=\(f.floor)">引用</a><a class="act reply" href="nodedesk://reply?floor=\(f.floor)">回复</a>\(f.canVote ? voteLinks(f) : "")</div>
            </section>

            """
        }
        out += "</body>\n</html>\n"
        return out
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

    /// 文本和属性值转义：& < > " '
    static func escape(_ s: String) -> String {
        var r = ""
        r.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": r += "&amp;"
            case "<": r += "&lt;"
            case ">": r += "&gt;"
            case "\"": r += "&quot;"
            case "'": r += "&#39;"
            default: r.append(ch)
            }
        }
        return r
    }
}
