import Foundation

/// 隐藏网页视图的状态（R6）。验证流程 `challenge` 和导航阶段 `phase` 是两个独立字段。
struct BridgeState: Equatable {
    enum Phase: Equatable {
        case idle, loading, probing, ready
        case failed(String)
    }

    struct Challenge: Equatable {
        /// 顶层导航去哪里做验证；接口路径一律用 "/"
        var target: String
        /// 验证页已变成正常页面，正在回到首页
        var returningHome = false
    }

    var phase: Phase = .idle
    var generation = 0
    var challenge: Challenge?
    var accepting = true
    var retryPending = false

    var isReady: Bool { phase == .ready && challenge == nil && accepting }
}

enum BridgeEvent: Equatable {
    case start
    case navStarted
    case navFinished(generation: Int, normalPage: Bool)
    case navFailed(generation: Int, message: String)
    case processTerminated
    case probeResult(generation: Int, ok: Bool)
    case challengeDetected(path: String)
    case challengeCancelled
    case retryFired
    case stopAccepting
    case resumeAccepting
}

enum BridgeEffect: Equatable {
    case load(String)
    case probe(generation: Int)
    case scheduleRetry
    case failInflight
    case failWaiters(SiteError)
    case resumeWaiters
    case showChallenge
    case hideChallenge
    case abortAll
    case stopLoading
}

/// 纯函数状态机：SiteBridge 只负责把 WebKit 回调翻译成事件、执行返回的副作用。
enum BridgeStateMachine {
    static let home = "/"

    static func reduce(_ s: inout BridgeState, _ event: BridgeEvent) -> [BridgeEffect] {
        switch event {
        case .start:
            s.phase = .loading
            return [.load(home)]

        case .navStarted:
            s.generation += 1
            if s.phase != .idle { s.phase = .loading }
            // R7：旧代次的在途调用一律结束
            return [.failInflight]

        case let .navFinished(g, normal):
            guard g == s.generation, s.accepting else { return [] }
            guard var ch = s.challenge else {
                s.phase = .probing
                return [.probe(generation: g)]
            }
            if !ch.returningHome {
                guard normal else { return [] } // 用户还在做验证
                ch.returningHome = true
                s.challenge = ch
                return [.load(home)]
            }
            if normal {
                s.phase = .probing
                return [.probe(generation: g)]
            }
            ch.returningHome = false // 回首页又碰到验证，继续等用户
            s.challenge = ch
            return []

        case let .navFailed(g, message):
            guard g == s.generation, s.accepting else { return [] }
            if s.challenge != nil { return [] } // 错误页留在验证窗口里给用户看
            s.phase = .failed(message)
            var effects: [BridgeEffect] = [.failWaiters(.bridgeUnavailable)]
            if !s.retryPending {
                s.retryPending = true
                effects.append(.scheduleRetry)
            }
            return effects

        case .processTerminated:
            guard s.accepting else { return [] }
            s.phase = .loading
            return [.failInflight, .load(s.challenge?.target ?? home)]

        case let .probeResult(g, ok):
            guard g == s.generation, s.accepting else { return [] }
            guard ok else {
                s.phase = .failed("页面脚本未就绪")
                var effects: [BridgeEffect] = [.failWaiters(.bridgeUnavailable)]
                if !s.retryPending {
                    s.retryPending = true
                    effects.append(.scheduleRetry)
                }
                return effects
            }
            s.phase = .ready
            let hadChallenge = s.challenge != nil
            s.challenge = nil
            return (hadChallenge ? [.hideChallenge] : []) + [.resumeWaiters]

        case let .challengeDetected(path):
            guard s.accepting, s.challenge == nil else { return [] } // 已有流程：合并
            let target = path.hasPrefix("/api/") ? home : path
            s.challenge = .init(target: target)
            return [.showChallenge, .load(target)]

        case .challengeCancelled:
            guard s.challenge != nil else { return [] }
            s.challenge = nil
            return [.hideChallenge, .failWaiters(.challenge), .load(home)]

        case .retryFired:
            s.retryPending = false
            guard s.accepting, s.challenge == nil else { return [] }
            return [.load(home)]

        case .stopAccepting:
            s.accepting = false
            let hadChallenge = s.challenge != nil
            s.challenge = nil
            s.phase = .idle
            return (hadChallenge ? [.hideChallenge] : []) + [.failWaiters(.cancelled), .abortAll, .failInflight, .stopLoading]

        case .resumeAccepting:
            s.accepting = true
            s.phase = .loading
            return [.load(home)]
        }
    }
}
