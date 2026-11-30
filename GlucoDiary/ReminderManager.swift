import Foundation
import Combine
import UserNotifications
import UIKit

/// Local, one-shot reminders. No server, remote push entitlement, background
/// polling, glucose values, insulin doses or notes are involved.
@MainActor
final class ReminderManager: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var nextReminderDate: Date?
    @Published private(set) var isRequestingPermission = false
    @Published private(set) var error: String?

    private let center: UNUserNotificationCenter
    private let defaults: UserDefaults
    private let delegate = ReminderPresentationDelegate()
    private var latestEntryDate: Date?
    private var revision = 0
    private var isReconciling = false
    private static let enabledKey = "threeHourReminderEnabled"

    init(center: UNUserNotificationCenter = .current(), defaults: UserDefaults = .standard) {
        self.center = center
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        center.delegate = delegate
    }

    var isAuthorized: Bool {
        Self.canNotify(authorization)
    }

    private static func canNotify(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    /// Called after successful persistence and on launch/foreground.
    func update(entries: [DiaryEntry], storageAvailable: Bool) {
        let latest = storageAvailable ? DiaryStats.latestDate(entries) : nil
        if latest != latestEntryDate {
            center.removeDeliveredNotifications(withIdentifiers: [ReminderPlan.identifier])
        }
        latestEntryDate = latest
        refresh()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        error = nil
        if !enabled {
            center.removePendingNotificationRequests(withIdentifiers: [ReminderPlan.identifier])
            center.removeDeliveredNotifications(withIdentifiers: [ReminderPlan.identifier])
            nextReminderDate = nil
            refresh()
            return
        }

        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined && isEnabled {
                do {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                } catch {
                    self.error = String(localized: "Не удалось запросить разрешение: \(error.localizedDescription)")
                }
            }
            isRequestingPermission = false
            refresh()
        }
    }

    func refresh() {
        revision += 1
        guard !isReconciling else { return }
        isReconciling = true
        Task { await reconcile() }
    }

    /// A single worker serializes updates. New edits change the revision, so
    /// an older async operation cannot remain the final scheduled reminder.
    private func reconcile() async {
        let backgroundTask = BackgroundTask(name: "Update diary reminder")
        defer {
            backgroundTask.end()
            isReconciling = false
        }

        while true {
            let currentRevision = revision
            let settings = await center.notificationSettings()
            guard currentRevision == revision else { continue }
            authorization = settings.authorizationStatus

            guard isEnabled, Self.canNotify(settings.authorizationStatus),
                  let due = ReminderPlan.nextDate(lastEntryDate: latestEntryDate) else {
                center.removePendingNotificationRequests(withIdentifiers: [ReminderPlan.identifier])
                nextReminderDate = nil
                return
            }

            let requests = await center.pendingNotificationRequests()
            guard currentRevision == revision else { continue }

            // Do not re-arm the same reminder every time the app becomes active.
            let existing = requests.first { $0.identifier == ReminderPlan.identifier }
            let scheduledDate = existing?.content.userInfo["dueAt"] as? Double
            if let scheduledDate, abs(scheduledDate - due.timeIntervalSince1970) < 0.5 {
                nextReminderDate = due
                return
            }

            center.removePendingNotificationRequests(withIdentifiers: [ReminderPlan.identifier])
            let remaining = due.timeIntervalSinceNow
            guard remaining > 0 else {
                nextReminderDate = nil
                return
            }
            let request = Self.request(due: due, delay: remaining)
            do {
                try await center.add(request)
                guard currentRevision == revision else { continue }
                error = nil
                nextReminderDate = due
                return
            } catch {
                guard currentRevision == revision else { continue }
                nextReminderDate = nil
                self.error = String(localized: "Напоминание не запланировано: \(error.localizedDescription)")
                return
            }
        }
    }

    static func request(due: Date, delay: TimeInterval) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Прошло 3 часа")
        content.body = String(localized: "С последней записи прошло 3 часа. Откройте дневник, если хотите добавить новую запись.")
        content.sound = .default
        content.threadIdentifier = "diary-reminders"
        content.userInfo = ["dueAt": due.timeIntervalSince1970]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        return UNNotificationRequest(identifier: ReminderPlan.identifier, content: content, trigger: trigger)
    }
}

/// Ends the background task on completion or, if iOS runs out of time first,
/// in the expiration handler, so the app is never killed for overrunning.
@MainActor
private final class BackgroundTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

private final class ReminderPresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                @escaping (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        completionHandler(id == ReminderPlan.identifier || SensorAlarmKind.isAlarm(id)
                          ? [.banner, .list, .sound] : [])
    }
}
