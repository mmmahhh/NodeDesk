import Foundation

/// R4：交给 callAsyncJavaScript 的源码全是常量，数据一律走 arguments。
enum BridgeScripts {
    static let http = "return JSON.stringify(await NodeDesk.request(id, path, method, body, headers));"
    static let parseFeed = "return JSON.stringify(NodeDesk.parseFeed(html));"
    static let parsePost = "return JSON.stringify(NodeDesk.parsePost(html, postId));"
    static let probe = "return typeof NodeDesk === 'object';"
    static let isNormalPage = "return typeof NodeDesk === 'object' && NodeDesk.isNormalPage();"
    static let abort = "NodeDesk.abort(id);"
    static let abortAll = "if (typeof NodeDesk === 'object') NodeDesk.abortAll();"

    static let source: String = {
        guard let url = Bundle.main.url(forResource: "nodedesk", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("nodedesk.js missing from app bundle")
        }
        return text
    }()
}

/// 对 nodedesk.js request 返回值的判定（纯函数，可单测）
enum HTTPOutcome: Equatable {
    case ok
    case challenge
    case loginRequired
    case rateLimited(TimeInterval)
    case http(Int)
}

extension HTTPRaw {
    static let defaultRetryAfter: TimeInterval = 3
    static let maxRetryAfter: TimeInterval = 30

    func classify() -> HTTPOutcome {
        if challenge { return .challenge }
        if loginRequired { return .loginRequired }
        switch status {
        case 200..<300: return .ok
        case 429:
            let seconds = retryAfter.flatMap(TimeInterval.init) ?? Self.defaultRetryAfter
            return .rateLimited(min(max(seconds, 0), Self.maxRetryAfter))
        case 401, 403: return .loginRequired
        default: return .http(status)
        }
    }
}
