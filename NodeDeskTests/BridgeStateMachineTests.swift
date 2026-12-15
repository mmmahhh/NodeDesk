import Testing
@testable import NodeDesk

@Suite struct BridgeStateMachineTests {
    /// 启动并走到 ready，返回状态
    private func readyState() -> BridgeState {
        var s = BridgeState()
        _ = BridgeStateMachine.reduce(&s, .start)
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        _ = BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: true))
        _ = BridgeStateMachine.reduce(&s, .probeResult(generation: s.generation, ok: true))
        return s
    }

    @Test func startupReachesReady() {
        var s = BridgeState()
        #expect(BridgeStateMachine.reduce(&s, .start) == [.load("/")])
        #expect(BridgeStateMachine.reduce(&s, .navStarted) == [.failInflight])
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: 1, normalPage: true)) == [.probe(generation: 1)])
        #expect(BridgeStateMachine.reduce(&s, .probeResult(generation: 1, ok: true)) == [.resumeWaiters])
        #expect(s.isReady)
    }

    @Test func staleCallbacksAreIgnored() {
        var s = readyState()
        let old = s.generation
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: old, normalPage: true)) == [])
        #expect(BridgeStateMachine.reduce(&s, .probeResult(generation: old, ok: true)) == [])
        #expect(BridgeStateMachine.reduce(&s, .navFailed(generation: old, message: "x")) == [])
        #expect(!s.isReady)
    }

    @Test func challengeSuccessFlow() {
        var s = readyState()
        #expect(BridgeStateMachine.reduce(&s, .challengeDetected(path: "/post-1-2")) == [.showChallenge, .load("/post-1-2")])
        #expect(!s.isReady)

        _ = BridgeStateMachine.reduce(&s, .navStarted)
        // 验证页本身加载完：不是正常页面，继续等用户，不会提前关窗
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: false)) == [])
        // 用户通过后站点跳回正常页面 → 回首页
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: true)) == [.load("/")])
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: true)) == [.probe(generation: s.generation)])
        #expect(BridgeStateMachine.reduce(&s, .probeResult(generation: s.generation, ok: true)) == [.hideChallenge, .resumeWaiters])
        #expect(s.isReady)
        #expect(s.challenge == nil)
    }

    @Test func apiChallengeUsesHomeAsTarget() {
        var s = readyState()
        #expect(BridgeStateMachine.reduce(&s, .challengeDetected(path: "/api/notification/unread-count")) == [.showChallenge, .load("/")])
    }

    @Test func concurrentChallengesMerge() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .challengeDetected(path: "/a"))
        #expect(BridgeStateMachine.reduce(&s, .challengeDetected(path: "/b")) == [])
        #expect(s.challenge?.target == "/a")
    }

    @Test func challengeCancelled() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .challengeDetected(path: "/a"))
        #expect(BridgeStateMachine.reduce(&s, .challengeCancelled) == [.hideChallenge, .failWaiters(.challenge), .load("/")])
        #expect(s.challenge == nil)
    }

    @Test func homeShowsChallengeAgainKeepsWaiting() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .challengeDetected(path: "/a"))
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        _ = BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: true))
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: false)) == [])
        #expect(s.challenge?.returningHome == false)
    }

    @Test func navigationFailureSchedulesOneRetry() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFailed(generation: s.generation, message: "offline")) == [.failWaiters(.bridgeUnavailable), .scheduleRetry])
        #expect(s.phase == .failed("offline"))
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFailed(generation: s.generation, message: "offline")) == [.failWaiters(.bridgeUnavailable)])
        #expect(BridgeStateMachine.reduce(&s, .retryFired) == [.load("/")])
        #expect(!s.retryPending)
    }

    @Test func failedNavigationDuringChallengeStaysInSheet() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .challengeDetected(path: "/a"))
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        #expect(BridgeStateMachine.reduce(&s, .navFailed(generation: s.generation, message: "x")) == [])
        #expect(s.challenge != nil)
    }

    @Test func processTerminationReloads() {
        var s = readyState()
        #expect(BridgeStateMachine.reduce(&s, .processTerminated) == [.failInflight, .load("/")])
        #expect(!s.isReady)
    }

    @Test func probeFailureRetries() {
        var s = BridgeState()
        _ = BridgeStateMachine.reduce(&s, .start)
        _ = BridgeStateMachine.reduce(&s, .navStarted)
        _ = BridgeStateMachine.reduce(&s, .navFinished(generation: 1, normalPage: false))
        #expect(BridgeStateMachine.reduce(&s, .probeResult(generation: 1, ok: false)) == [.failWaiters(.bridgeUnavailable), .scheduleRetry])
    }

    @Test func stopAcceptingRejectsEverything() {
        var s = readyState()
        _ = BridgeStateMachine.reduce(&s, .challengeDetected(path: "/a"))
        #expect(BridgeStateMachine.reduce(&s, .stopAccepting) == [.hideChallenge, .failWaiters(.cancelled), .abortAll, .failInflight, .stopLoading])
        #expect(!s.isReady)
        // 退出期间的回调和新验证都被忽略
        #expect(BridgeStateMachine.reduce(&s, .challengeDetected(path: "/b")) == [])
        #expect(BridgeStateMachine.reduce(&s, .navFinished(generation: s.generation, normalPage: true)) == [])
        #expect(BridgeStateMachine.reduce(&s, .retryFired) == [])
        #expect(BridgeStateMachine.reduce(&s, .resumeAccepting) == [.load("/")])
        #expect(s.accepting)
    }
}

@Suite struct HTTPOutcomeTests {
    private func raw(_ status: Int, retryAfter: String? = nil, challenge: Bool = false, login: Bool = false) -> HTTPRaw {
        HTTPRaw(status: status, retryAfter: retryAfter, challenge: challenge, loginRequired: login, text: "")
    }

    @Test func classifies() {
        #expect(raw(200).classify() == .ok)
        #expect(raw(403, challenge: true).classify() == .challenge)
        #expect(raw(200, login: true).classify() == .loginRequired)
        #expect(raw(401).classify() == .loginRequired)
        #expect(raw(403).classify() == .loginRequired)
        #expect(raw(429).classify() == .rateLimited(3))
        #expect(raw(429, retryAfter: "7").classify() == .rateLimited(7))
        #expect(raw(429, retryAfter: "999").classify() == .rateLimited(30))
        #expect(raw(429, retryAfter: "soon").classify() == .rateLimited(3))
        #expect(raw(500).classify() == .http(500))
    }

    @Test func mapsJSErrors() {
        let js = { (m: String) in NSError(domain: "WKErrorDomain", code: 4, userInfo: ["WKJavaScriptExceptionMessage": m]) }
        #expect(SiteError.from(js("Error: BAD_PATH")) == .badPath)
        #expect(SiteError.from(js("Error: STRUCTURE")) == .structureChanged)
        #expect(SiteError.from(js("AbortError: The operation was aborted.")) == .network("请求超时"))
        #expect(SiteError.from(CancellationError()) == .cancelled)
    }
}

import Foundation
