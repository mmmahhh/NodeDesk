import Foundation
import WebKit

/// 站点请求的入口：SiteClient 只依赖这个协议，测试用假实现。
@MainActor
protocol SiteTransport: AnyObject {
    /// 只返回 2xx；其余按 HTTPOutcome 抛 SiteError
    func http(_ path: String, method: String, body: Data?, headers: [String: String]) async throws -> HTTPRaw
    func parseFeed(_ html: String) async throws -> FeedPage
    func parsePost(_ html: String, postId: Int) async throws -> PostPage
    func parseLinks(_ html: String, kind: LinkPage) async throws -> [SiteLink]
}

/// 隐藏 WKWebView：在站点页面的 .defaultClient 世界里 fetch + 解析。
/// 状态转换全在 BridgeStateMachine，这里只翻译 WebKit 回调和执行副作用。
@MainActor
final class SiteBridge: NSObject, ObservableObject, SiteTransport {
    static let origin = URL(string: "https://www.nodeseek.com")!
    static let readyTimeout: Duration = .seconds(20)
    /// 用户做验证需要时间，等待上限放宽
    static let challengeTimeout: Duration = .seconds(300)
    static let retryDelay: Duration = .seconds(3)

    let webView: WKWebView
    @Published private(set) var isChallengeVisible = false
    @Published private(set) var phase: BridgeState.Phase = .idle

    private var state = BridgeState()
    /// 会话代次（R9）：退出登录时加一，旧请求在每次发出和重试前核对，不会带着新账号的 cookie 发出
    private(set) var epoch = 0
    private let permits = PermitQueue(limit: 2)
    private var readyWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var inflight: [UUID: CheckedContinuation<String, Error>] = [:]
    private var navigationGenerations: [ObjectIdentifier: Int] = [:]

    init(dataStore: WKWebsiteDataStore = .default()) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.userContentController.addUserScript(
            WKUserScript(source: BridgeScripts.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        super.init()
        webView.navigationDelegate = self
    }

    func start() {
        send(.start)
    }

    // MARK: - 退出登录（R9）

    /// 关闭请求入口：排队和在途的请求全部取消。
    func stopAccepting() {
        epoch += 1
        permits.failAll(SiteError.cancelled)
        send(.stopAccepting)
    }

    /// 网站数据删除完成后重新开放，等页面就绪再返回。
    func resumeAccepting() async throws {
        send(.resumeAccepting)
        try await waitUntilReady()
    }

    var isAccepting: Bool { state.accepting }

    func cancelChallenge() {
        send(.challengeCancelled)
    }

    // MARK: - SiteTransport

    func http(_ path: String, method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) async throws -> HTTPRaw {
        let isRead = method == "GET"
        let epoch = self.epoch
        var attempt = 0
        while true {
            attempt += 1
            guard epoch == self.epoch else { throw SiteError.cancelled }
            let raw: HTTPRaw
            do {
                raw = try await performOnce(path, method: method, body: body, headers: headers, epoch: epoch)
            } catch SiteError.bridgeUnavailable where isRead && attempt == 1 {
                // R7：读请求在网页视图恢复后重试一次；写请求不重试
                try await waitUntilReady()
                continue
            }
            // 结果晚于退出登录才到：丢弃
            guard epoch == self.epoch else { throw SiteError.cancelled }
            switch raw.classify() {
            case .ok:
                return raw
            case .challenge:
                send(.challengeDetected(path: path))
                try await waitUntilReady()
                // R6：读请求重试一次；写请求让用户重新发送
                if isRead && attempt == 1 { continue }
                throw SiteError.challenge
            case .loginRequired:
                throw SiteError.notLoggedIn
            case .rateLimited(let seconds):
                // 写请求不自动重发
                guard isRead, attempt == 1 else { throw SiteError.rateLimited(seconds) }
                try await Task.sleep(for: .seconds(seconds))
                continue
            case .http(let code):
                throw raw.siteMessage.map(SiteError.network) ?? SiteError.http(code)
            }
        }
    }

    func parseFeed(_ html: String) async throws -> FeedPage {
        try decode(try await evaluate(BridgeScripts.parseFeed, args: ["html": html]))
    }

    func parsePost(_ html: String, postId: Int) async throws -> PostPage {
        try decode(try await evaluate(BridgeScripts.parsePost, args: ["html": html, "postId": postId]))
    }

    func parseLinks(_ html: String, kind: LinkPage) async throws -> [SiteLink] {
        try decode(try await evaluate(BridgeScripts.parseLinks, args: ["html": html, "kind": kind.rawValue]))
    }

    // MARK: - 请求执行

    private func performOnce(_ path: String, method: String, body: Data?, headers: [String: String], epoch: Int) async throws -> HTTPRaw {
        guard state.accepting else { throw SiteError.cancelled }
        let permit: Permit
        do {
            permit = try await permits.acquire()
        } catch {
            throw SiteError.from(error)
        }
        defer { permit.release() }
        try Task.checkCancellation()
        guard state.accepting else { throw SiteError.cancelled }

        let requestID = UUID().uuidString
        let args: [String: Any] = [
            "id": requestID, "path": path, "method": method,
            "body": body.map { String(decoding: $0, as: UTF8.self) } ?? NSNull(),
            "headers": headers,
        ]
        return try decode(try await evaluate(BridgeScripts.http, args: args, abortRequestID: requestID, epoch: epoch))
    }

    /// 执行常量脚本，返回 JSON 字符串。绑定当前导航代次（R7），可取消（R8）。
    private func evaluate(_ script: String, args: [String: Any], abortRequestID: String? = nil, epoch: Int? = nil) async throws -> String {
        try await waitUntilReady()
        // 等待期间可能已经退出登录：登记在途、执行脚本之前同步再核对一次（R9）
        guard state.accepting, epoch.map({ $0 == self.epoch }) ?? true else { throw SiteError.cancelled }
        guard state.isReady else { throw SiteError.bridgeUnavailable }
        // 等待期间调用方已取消（如切帖取消了还在排队的写请求）：不发出
        try Task.checkCancellation()
        let id = UUID()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                    if Task.isCancelled {
                        c.resume(throwing: CancellationError())
                        return
                    }
                    inflight[id] = c
                    webView.callAsyncJavaScript(script, arguments: args, in: nil, in: .defaultClient) { [weak self] result in
                        MainActor.assumeIsolated {
                            self?.finishInflight(id, result.flatMap { value in
                                (value as? String).map { .success($0) } ?? .failure(SiteError.structureChanged)
                            })
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in self.cancelInflight(id, abortRequestID: abortRequestID) }
            }
        } catch {
            throw SiteError.from(error)
        }
    }

    private func finishInflight(_ id: UUID, _ result: Result<String, Error>) {
        inflight.removeValue(forKey: id)?.resume(with: result)
    }

    private func cancelInflight(_ id: UUID, abortRequestID: String?) {
        guard let c = inflight.removeValue(forKey: id) else { return }
        c.resume(throwing: CancellationError())
        if let abortRequestID {
            webView.callAsyncJavaScript(BridgeScripts.abort, arguments: ["id": abortRequestID], in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    private func decode<T: Decodable>(_ text: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: Data(text.utf8))
        } catch {
            throw SiteError.structureChanged
        }
    }

    // MARK: - 就绪等待

    private func waitUntilReady() async throws {
        guard state.accepting else { throw SiteError.cancelled }
        if state.isReady { return }
        if case .failed = state.phase, state.challenge == nil { throw SiteError.bridgeUnavailable }

        let id = UUID()
        let timeout = state.challenge == nil ? Self.readyTimeout : Self.challengeTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeWaiter(id, with: .failure(SiteError.bridgeUnavailable))
        }
        defer { timer.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        c.resume(throwing: CancellationError())
                    } else {
                        readyWaiters[id] = c
                    }
                }
            } onCancel: {
                Task { @MainActor in self.resumeWaiter(id, with: .failure(CancellationError())) }
            }
        } catch {
            throw SiteError.from(error)
        }
    }

    private func resumeWaiter(_ id: UUID, with result: Result<Void, Error>) {
        readyWaiters.removeValue(forKey: id)?.resume(with: result)
    }

    // MARK: - 状态机驱动

    private func send(_ event: BridgeEvent) {
        let effects = BridgeStateMachine.reduce(&state, event)
        phase = state.phase
        effects.forEach(run)
    }

    private func run(_ effect: BridgeEffect) {
        switch effect {
        case .load(let path):
            let url = URL(string: path, relativeTo: Self.origin)!.absoluteURL
            webView.load(URLRequest(url: url))
        case .probe(let generation):
            webView.callAsyncJavaScript(BridgeScripts.probe, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
                MainActor.assumeIsolated {
                    let ok = (try? result.get()) as? Bool ?? false
                    self?.send(.probeResult(generation: generation, ok: ok))
                }
            }
        case .scheduleRetry:
            Task { [weak self] in
                try? await Task.sleep(for: Self.retryDelay)
                self?.send(.retryFired)
            }
        case .failInflight:
            let pending = inflight
            inflight = [:]
            pending.values.forEach { $0.resume(throwing: SiteError.bridgeUnavailable) }
        case .failWaiters(let error):
            let pending = readyWaiters
            readyWaiters = [:]
            pending.values.forEach { $0.resume(throwing: error) }
        case .resumeWaiters:
            let pending = readyWaiters
            readyWaiters = [:]
            pending.values.forEach { $0.resume() }
        case .showChallenge:
            isChallengeVisible = true
        case .hideChallenge:
            isChallengeVisible = false
        case .abortAll:
            webView.callAsyncJavaScript(BridgeScripts.abortAll, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
        case .stopLoading:
            webView.stopLoading()
        }
    }

    private func generation(of navigation: WKNavigation?) -> Int {
        navigation.flatMap { navigationGenerations[ObjectIdentifier($0)] } ?? -1
    }
}

// MARK: - WKNavigationDelegate

extension SiteBridge: WKNavigationDelegate {
    /// R3：顶层只允许站点 origin；子框架（验证组件）放行
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame ?? true else { return .allow }
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "about" { return .allow }
        let host = url.host?.lowercased()
        let allowed = url.scheme == "https" && (host == "www.nodeseek.com" || host == "nodeseek.com") && url.port == nil
        return allowed ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        send(.navStarted)
        if let navigation { navigationGenerations[ObjectIdentifier(navigation)] = state.generation }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let generation = generation(of: navigation)
        if let navigation { navigationGenerations.removeValue(forKey: ObjectIdentifier(navigation)) }
        webView.callAsyncJavaScript(BridgeScripts.isNormalPage, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                let normal = (try? result.get()) as? Bool ?? false
                self?.send(.navFinished(generation: generation, normalPage: normal))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        send(.processTerminated)
    }

    private func navigationFailed(_ navigation: WKNavigation?, _ error: Error) {
        let generation = generation(of: navigation)
        if let navigation { navigationGenerations.removeValue(forKey: ObjectIdentifier(navigation)) }
        // 被新导航顶替的取消不算失败
        if (error as NSError).code == NSURLErrorCancelled { return }
        send(.navFailed(generation: generation, message: error.localizedDescription))
    }
}
