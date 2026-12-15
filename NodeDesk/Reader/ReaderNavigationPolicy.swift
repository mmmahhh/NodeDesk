import Foundation
import WebKit

enum ReaderAction: Sendable, Equatable {
    case quote(Int)
    case reply(Int)
    case openPost(id: Int, page: Int, floor: Int?)
    case external(URL)
}

/// 阅读区导航决策（纯函数）。`createWebViewWith`（target=_blank）也走 `decide`，
/// 调用方传入 navigationAction.navigationType 原值和 sourceFrame.isMainFrame，不做改写。
enum ReaderNavigationPolicy {
    enum Decision: Sendable, Equatable {
        case allow
        case cancel
        case action(ReaderAction)
    }

    static func decide(type: WKNavigationType, isMainFrame: Bool, url: URL, isInitialLoad: Bool, floors: Set<Int>) -> Decision {
        if isInitialLoad { return .allow }
        guard type == .linkActivated, isMainFrame else { return .cancel }

        if url.scheme?.lowercased() == "nodedesk" {
            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let floor = comps.queryItems?.first(where: { $0.name == "floor" })?.value.flatMap(asciiInt),
                  floors.contains(floor)
            else { return .cancel }
            switch comps.host {
            case "quote": return .action(.quote(floor))
            case "reply": return .action(.reply(floor))
            default: return .cancel
            }
        }

        return route(url).map(Decision.action) ?? .cancel
    }

    /// 站内帖子 → openPost；其它带 host 的 http(s) → external；其余 nil（含 nodedesk:）。私信气泡也复用。
    static func route(_ url: URL) -> ReaderAction? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty
        else { return nil }

        if scheme == "https", host == "www.nodeseek.com" || host == "nodeseek.com", comps.port == nil,
           let (id, page) = postPath(comps.percentEncodedPath) {
            switch comps.percentEncodedFragment {
            case nil, "": return .openPost(id: id, page: page, floor: nil)
            case let frag?:
                if let floor = asciiInt(frag) { return .openPost(id: id, page: page, floor: floor) }
            }
        }
        return .external(url)
    }

    /// 完全匹配 `^/post-(\d+)-(\d+)$`（仅 ASCII 数字）。
    private static func postPath(_ path: String) -> (Int, Int)? {
        guard path.hasPrefix("/post-") else { return nil }
        let parts = path.dropFirst("/post-".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = asciiInt(parts[0]), let page = asciiInt(parts[1]) else { return nil }
        return (id, page)
    }

    /// 只接受非空的 ASCII 数字串（拒绝 "+1"、"-1"、全角数字、溢出）。
    private static func asciiInt<S: StringProtocol>(_ s: S) -> Int? {
        guard !s.isEmpty, s.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(s)
    }
}
