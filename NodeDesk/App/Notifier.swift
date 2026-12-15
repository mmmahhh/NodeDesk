import AppKit
import UserNotifications

/// 系统通知：发送和点击回调。点击时会话已变就只激活 App。
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (@MainActor (InboxModel.Tab, Int) -> Void)?
    private(set) var isDenied = false

    private var center: UNUserNotificationCenter? {
        // 单元测试宿主没有正式的 bundle 环境，不碰通知中心
        AppModel.isRunningTests ? nil : UNUserNotificationCenter.current()
    }

    func activate() {
        center?.delegate = self
    }

    /// 第一次登录后请求权限；拒绝过就不再请求
    func requestAuthorization() async {
        guard let center else { return }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            isDenied = !((try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false)
        case .denied:
            isDenied = true
        default:
            isDenied = false
        }
    }

    func deliver(_ notice: UnreadNotice, session: Int) {
        guard let center, !isDenied else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = ["tab": notice.tab.rawValue, "session": session]
        center.add(UNNotificationRequest(identifier: "unread", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let tab = (info["tab"] as? String).flatMap(InboxModel.Tab.init) ?? .reply
        let session = info["session"] as? Int ?? -1
        await MainActor.run {
            NSApp.activate()
            onOpen?(tab, session)
        }
    }
}
