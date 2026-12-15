import Foundation

/// 每日自动签到的"今天试过没有"：每个账号每个北京日期在一次运行里最多试一次。
/// 只有签到真正被接受（不在忙）才记，失败也不重试，等下次启动或第二天。
struct AutoCheckInLedger {
    private(set) var attempted: Set<String> = []

    /// 满足条件就调用 start；start 返回 true（被接受）才记为已试。返回是否发起了
    @MainActor
    mutating func run(enabled: Bool, uid: Int?, isDoneToday: Bool, now: Date, start: () -> Bool) -> Bool {
        guard enabled, let uid, uid > 0, !isDoneToday else { return false }
        let key = "\(uid)@\(CheckInStore.day(now))"
        guard !attempted.contains(key), start() else { return false }
        attempted.insert(key)
        return true
    }
}
