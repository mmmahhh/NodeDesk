import Foundation

enum SiteError: Error, Equatable, LocalizedError {
    case challenge
    case rateLimited(TimeInterval)
    case notLoggedIn
    case http(Int)
    case structureChanged
    case network(String)
    case badPath
    case cancelled
    case bridgeUnavailable

    var errorDescription: String? {
        switch self {
        case .challenge: "需要完成站点验证"
        case .rateLimited: "请求太频繁，请稍后再试"
        case .notLoggedIn: "请先登录"
        case .http(let code): "站点返回错误（HTTP \(code)）"
        case .structureChanged: "站点页面结构可能已变化"
        case .network(let message): message
        case .badPath: "不允许的请求地址"
        case .cancelled: "已取消"
        case .bridgeUnavailable: "暂时连不上站点，请稍后重试"
        }
    }

    /// 界面不显示取消
    var isSilent: Bool { self == .cancelled }

    /// 把 Swift 取消和 WebKit 的 JS 异常映射成 SiteError
    static func from(_ error: Error) -> SiteError {
        if let e = error as? SiteError { return e }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        let message = (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
        if message.contains("BAD_PATH") { return .badPath }
        if message.contains("STRUCTURE") { return .structureChanged }
        if message.contains("AbortError") || message.contains("aborted") { return .network("请求超时") }
        if message.contains("Failed to fetch") || message.contains("Load failed") || message.contains("NetworkError") {
            return .network("网络错误，请检查连接")
        }
        return .network(message)
    }
}
