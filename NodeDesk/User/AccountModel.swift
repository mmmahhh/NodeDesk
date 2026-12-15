import Foundation

@MainActor
protocol AccountSource: AnyObject {
    func checkIn(random: Bool, uid: Int) async throws -> CheckInOutcome
    func todayProgress() async throws -> TodayProgress
    func credit(page: Int) async throws -> [LedgerEntry]
    func stardust(uid: Int) async throws -> [LedgerEntry]
    func fans(_ list: FanList) async throws -> [FanMember]
}

extension SiteClient: AccountSource {}

/// 每个账号今天签过没有：uid → 北京时间的日期
struct CheckInStore {
    static let key = "checkInDays"
    let defaults: UserDefaults

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    func isDone(uid: Int, now: Date = Date()) -> Bool {
        (defaults.dictionary(forKey: Self.key)?[String(uid)] as? String) == Self.day(now)
    }

    func markDone(uid: Int, now: Date = Date()) {
        var days = defaults.dictionary(forKey: Self.key) ?? [:]
        days[String(uid)] = Self.day(now)
        defaults.set(days, forKey: Self.key)
    }
}

/// 我的账户：签到、今日进度、鸡腿 / 星辰账簿、关注 / 粉丝
@MainActor
final class AccountModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case progress = "进度与等级"
        case credit = "鸡腿"
        case stardust = "星辰"
        case fans = "关注与粉丝"
        var id: String { rawValue }
    }

    @Published var tab: Tab = .progress { didSet { if tab != oldValue { load() } } }
    @Published var fanList: FanList = .follow { didSet { if fanList != oldValue, tab == .fans { load() } } }
    @Published private(set) var uid: Int?
    @Published private(set) var progress: TodayProgress?
    @Published private(set) var credit: [LedgerEntry] = []
    @Published private(set) var creditPage = 1
    @Published private(set) var stardust: [LedgerEntry] = []
    @Published private(set) var fans: [FanMember] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    @Published private(set) var isCheckingIn = false
    @Published private(set) var checkInMessage: String?
    /// 签到成功或已签到后调用（刷新侧栏的鸡腿数）
    var onCheckedIn: (() -> Void)?

    private var loadToken = 0
    private var checkInToken = 0
    private var checkInTask: Task<Void, Never>?
    private var isAutoCheckIn = false
    private let source: AccountSource
    private let store: CheckInStore
    private let now: () -> Date

    init(source: AccountSource, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.source = source
        store = CheckInStore(defaults: defaults)
        self.now = now
    }

    func isCheckedInToday(uid: Int) -> Bool { store.isDone(uid: uid, now: now()) }

    // MARK: - 签到

    /// 返回是否接受（正在签到时不接受）。
    /// stillWanted：自动签到传入，真正发请求前再核对一次开关；关掉开关时调 cancelAutoCheckIn
    @discardableResult
    func checkIn(random: Bool, uid: Int, stillWanted: (@MainActor () -> Bool)? = nil) -> Bool {
        guard !isCheckingIn, uid > 0 else { return false }
        checkInToken += 1
        isAutoCheckIn = stillWanted != nil
        let token = checkInToken
        // 按提交时的日期记：零点前提交、零点后才返回的，不能把第二天记成已签到
        let submittedAt = now()
        isCheckingIn = true
        checkInMessage = nil
        checkInTask = Task {
            defer { if token == checkInToken { isCheckingIn = false } }
            // reset 发生在任务开始前：旧账号的签到不发出
            guard token == checkInToken, !Task.isCancelled, stillWanted?() ?? true else { return }
            do {
                let outcome = try await source.checkIn(random: random, uid: uid)
                guard token == checkInToken else { return }
                store.markDone(uid: uid, now: submittedAt)
                switch outcome {
                case .done(let gain, _): checkInMessage = gain.map { "签到成功，获得 \($0) 个鸡腿" } ?? "签到成功"
                case .alreadyDone: checkInMessage = "今天已经签到过了"
                }
                onCheckedIn?()
            } catch {
                guard token == checkInToken else { return }
                let e = SiteError.from(error)
                if !e.isSilent { checkInMessage = "签到失败：\(e.localizedDescription)" }
            }
        }
        return true
    }

    /// 关闭自动签到 / 退出登录：取消还没完成的自动签到（手动的不动）
    func cancelAutoCheckIn() {
        guard isCheckingIn, isAutoCheckIn else { return }
        checkInToken += 1
        checkInTask?.cancel()
        checkInTask = nil
        isCheckingIn = false
    }

    // MARK: - 账户页

    func open(uid: Int, tab: Tab) {
        guard uid > 0 else { return }
        if uid != self.uid { clearData() }
        self.uid = uid
        if self.tab == tab { load() } else { self.tab = tab }   // didSet 会 load
    }

    func setCreditPage(_ page: Int) {
        guard page >= 1, page != creditPage else { return }
        creditPage = page
        if tab == .credit { load() }
    }

    func load() {
        guard let uid else { return }
        loadToken += 1
        let token = loadToken
        let tab = tab, fanList = fanList, page = creditPage
        isLoading = true
        error = nil
        Task {
            do {
                switch tab {
                case .progress:
                    let p = try await source.todayProgress()
                    guard token == loadToken else { return }
                    progress = p
                case .credit:
                    let list = try await source.credit(page: page)
                    guard token == loadToken else { return }
                    credit = list
                case .stardust:
                    let list = try await source.stardust(uid: uid)
                    guard token == loadToken else { return }
                    stardust = list
                case .fans:
                    let list = try await source.fans(fanList)
                    guard token == loadToken else { return }
                    fans = list
                }
                isLoading = false
            } catch {
                guard token == loadToken else { return }
                isLoading = false
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e.localizedDescription }
            }
        }
    }

    /// 关闭账户页：在途结果作废，签到不受影响
    func close() {
        loadToken += 1
        isLoading = false
    }

    /// 换账号 / 退出登录：账户页和签到的在途结果都作废
    func reset() {
        close()
        checkInToken += 1
        checkInTask?.cancel()   // 还在排队的请求不再发出；已发出的结果靠 token 丢弃
        checkInTask = nil
        isCheckingIn = false
        checkInMessage = nil
        uid = nil
        clearData()
    }

    private func clearData() {
        progress = nil
        credit = []
        creditPage = 1
        stardust = []
        fans = []
        error = nil
    }
}
