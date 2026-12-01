import Foundation
import UserNotifications

enum AlertNotifications {
    private final class PresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler(.banner)
        }
    }

    private static let presentationDelegate = PresentationDelegate()
    @MainActor private static var pending: [String] = []
    @MainActor private static var checkingPermission = false

    static func post(_ message: String) {
        Task { @MainActor in
            pending.append(message)
            await authorizeAndDeliver()
        }
    }

    /// May also be called directly from an explicit settings action.
    @MainActor static func authorizeAndDeliver() async {
        guard !checkingPermission else { return }
        checkingPermission = true
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let authorized: Bool
        do {
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: authorized = try await center.requestAuthorization(options: [.alert])
            case .authorized, .provisional: authorized = true
            default: authorized = false
            }
        } catch {
            NSLog("Ticker notification authorization failed: %@", error.localizedDescription)
            authorized = false
        }
        let messages = pending
        pending.removeAll()
        checkingPermission = false
        guard authorized else { return }
        for message in messages {
            let content = UNMutableNotificationContent()
            content.title = "Ticker"
            content.body = message
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do { try await center.add(request) }
            catch { NSLog("Ticker notification delivery failed: %@", error.localizedDescription) }
        }
    }
}
