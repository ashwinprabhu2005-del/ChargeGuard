import Foundation
import AppKit
import UserNotifications
import ChargeGuardShared

/// Posts local notifications for status transitions, honouring the notify* preferences.
///
/// Spam protection: each event kind has a cooldown, deliveries of the same kind replace the
/// previous one in Notification Center (stable identifier), and the first status after
/// launch or reconnect is treated as a baseline.
///
/// `UNUserNotificationCenter.current()` raises an exception in processes without a bundle
/// identifier (e.g. `.build/debug/ChargeGuardApp`), so everything is a no-op unless the app
/// runs from a proper .app bundle.
@MainActor
final class NotificationManager: NSObject {
    static let shared = NotificationManager()

    private weak var model: AppModel?
    private var lastDelivered: [String: Date] = [:]
    private var configured = false

    var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private var center: UNUserNotificationCenter? {
        isAvailable ? UNUserNotificationCenter.current() : nil
    }

    func configure(model: AppModel) {
        self.model = model
        guard !configured, let center else { return }
        configured = true
        center.delegate = self
    }

    /// Asks for permission the first time any notification preference is on. `completion`
    /// runs on the main actor once the answer is known.
    func requestAuthorizationIfNeeded(completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard let center else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                if let completion { Task { @MainActor in completion() } }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                if let completion { Task { @MainActor in completion() } }
            }
        }
    }

    // MARK: Event sources

    func process(previous: HelperStatus?, current: HelperStatus, model: AppModel) {
        let rt = model.runtime
        let events = StatusTransitionDetector.events(previous: previous, current: current) { command in
            rt.userRecentlyRan([command])
        }
        for event in events { deliver(event, prefs: model.prefs) }
    }

    func helperBecameUnreachable(model: AppModel) {
        deliver(.helperUnreachable, prefs: model.prefs)
    }

    // MARK: Delivery

    private func deliver(_ event: StatusNotificationEvent, prefs: AppPreferences) {
        guard event.isEnabled(in: prefs), let center else { return }
        let now = Date()
        if let last = lastDelivered[event.kind], now.timeIntervalSince(last) < event.cooldown { return }
        lastDelivered[event.kind] = now

        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = event == .helperUnreachable ? .default : nil
        content.threadIdentifier = "chargeguard.status"
        let request = UNNotificationRequest(identifier: "chargeguard.\(event.kind)", content: content, trigger: nil)
        center.add(request) { _ in }
    }
}

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// Show banners even while ChargeGuard is the active app (it usually is, as a menu bar app).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    /// Clicking a notification opens the dashboard.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
        Task { @MainActor in
            self.model?.openMainWindow(.dashboard)
        }
    }
}
