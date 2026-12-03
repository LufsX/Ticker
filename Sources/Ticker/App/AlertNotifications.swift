import Foundation
import UserNotifications

enum AlertNotifications {
    private final class PresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }
    }

    private static let presentationDelegate = PresentationDelegate()
    @MainActor private static var pending: [AlertEvent] = []
    @MainActor private static var checkingPermission = false

    static func post(_ event: AlertEvent) {
        Task { @MainActor in
            pending.append(event)
            await authorizeAndDeliver()
        }
    }

    @MainActor static func sendTestNotification() async -> (ok: Bool, message: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let authorized = await requestAuthorization(center: center)
        guard authorized else {
            return (false, L("通知权限未开启，请在系统设置 → 通知中允许 Ticker。"))
        }
        let content = UNMutableNotificationContent()
        content.title = L("Ticker 测试通知")
        content.body = L("系统告警通知已就绪，触发条件满足时将在此提醒。")
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await center.add(request)
            return (true, L("已发送测试通知"))
        } catch {
            return (false, L("发送测试通知失败：%@", error.localizedDescription))
        }
    }

    @MainActor private static func requestAuthorization(center: UNUserNotificationCenter) async -> Bool {
        do {
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: return try await center.requestAuthorization(options: [.alert, .sound])
            case .authorized, .provisional: return true
            default: return false
            }
        } catch {
            NSLog("Ticker notification authorization failed: %@", error.localizedDescription)
            return false
        }
    }

    /// May also be called directly from an explicit settings action.
    @MainActor static func authorizeAndDeliver() async {
        guard !checkingPermission else { return }
        checkingPermission = true
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let authorized = await requestAuthorization(center: center)
        let events = pending
        pending.removeAll()
        checkingPermission = false
        guard authorized else { return }
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            if event.sound { content.sound = .default }
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do { try await center.add(request) }
            catch { NSLog("Ticker notification delivery failed: %@", error.localizedDescription) }
        }
    }
}
