import Foundation
import Combine
import UserNotifications

/// Sensor alarms: local notifications only. They compare unverified sensor
/// values with the user's own thresholds and never suggest a treatment.
enum SensorAlarmKind: String, CaseIterable, Codable {
    case low, high, signalLoss

    /// Never equal to the diary's "GlucoDiary.three-hour-reminder".
    var identifier: String { "GlucoDiary.sensor-alarm.\(rawValue)" }

    static func isAlarm(_ identifier: String) -> Bool {
        allCases.contains { $0.identifier == identifier }
    }
}

struct SensorAlarmSettings: Equatable {
    enum Key {
        static let lowEnabled = "sensorAlarmLowEnabled"
        static let highEnabled = "sensorAlarmHighEnabled"
        static let signalLossEnabled = "sensorAlarmSignalLossEnabled"
        static let signalLossMinutes = "sensorAlarmSignalLossMinutes"
        static let repeatMinutes = "sensorAlarmRepeatMinutes"
    }

    static let defaultSignalLossMinutes = 20
    static let defaultRepeatMinutes = 30
    static let signalLossChoices = [10, 15, 20, 30, 45, 60, 90, 120]
    /// 0 = notify once per episode.
    static let repeatChoices = [0, 15, 30, 60]
    /// The value must move this far back past the threshold before an
    /// episode ends, so values hovering at the threshold do not re-alarm.
    static let hysteresisMmol = 0.3

    // All alarms are off by default. The thresholds are the glucose range
    // from Settings ("Диапазон глюкозы"): an alarm means "below / above range".
    var lowEnabled = false
    var lowMmol = RangeSettings.defaultLow
    var highEnabled = false
    var highMmol = RangeSettings.defaultHigh
    var signalLossEnabled = false
    var signalLossMinutes = defaultSignalLossMinutes
    var repeatMinutes = defaultRepeatMinutes

    var anyEnabled: Bool { lowEnabled || highEnabled || signalLossEnabled }

    static func load(_ defaults: UserDefaults = .standard) -> SensorAlarmSettings {
        var s = SensorAlarmSettings()
        s.lowEnabled = defaults.bool(forKey: Key.lowEnabled)
        s.highEnabled = defaults.bool(forKey: Key.highEnabled)
        s.signalLossEnabled = defaults.bool(forKey: Key.signalLossEnabled)
        if let v = defaults.object(forKey: RangeSettings.lowKey) as? Double, v > 0 { s.lowMmol = v }
        if let v = defaults.object(forKey: RangeSettings.highKey) as? Double, v > s.lowMmol { s.highMmol = v }
        if let v = defaults.object(forKey: Key.signalLossMinutes) as? Int, signalLossChoices.contains(v) {
            s.signalLossMinutes = v
        }
        if let v = defaults.object(forKey: Key.repeatMinutes) as? Int, repeatChoices.contains(v) { s.repeatMinutes = v }
        return s
    }
}

/// What has already been notified, kept across background relaunches so a
/// restart does not repeat an alarm.
struct SensorAlarmState: Codable, Equatable {
    var lowNotifiedAt: Date?
    var highNotifiedAt: Date?
}

struct SensorAlarmAlert: Equatable {
    let kind: SensorAlarmKind
    let reading: SensorReading
}

enum SensorAlarmEvaluator {
    /// Readings older than this are history (NFC backfill, catch-up after a
    /// gap) and never raise low/high alarms.
    static let freshness: TimeInterval = 5 * 60

    /// Decides on the newest reading only.
    static func evaluate(newest reading: SensorReading?, settings: SensorAlarmSettings,
                         state: SensorAlarmState, now: Date) -> (alerts: [SensorAlarmAlert], state: SensorAlarmState) {
        var state = state
        if !settings.lowEnabled { state.lowNotifiedAt = nil }
        if !settings.highEnabled { state.highNotifiedAt = nil }
        guard let reading, now.timeIntervalSince(reading.date) <= freshness,
              reading.date.timeIntervalSince(now) < 60 else { return ([], state) }

        // The value as displayed (one decimal), so the alarm agrees with the screen.
        let mmol = SensorStats.roundedMmol(reading)
        let repeatAfter = settings.repeatMinutes > 0 ? TimeInterval(settings.repeatMinutes * 60) : nil
        func due(_ last: Date?) -> Bool {
            guard let last else { return true }
            guard let repeatAfter else { return false }
            return now.timeIntervalSince(last) >= repeatAfter - 1
        }

        var alerts: [SensorAlarmAlert] = []
        if settings.lowEnabled {
            // Same rule as the reports: a value exactly on a boundary is in range.
            if mmol < settings.lowMmol {
                if due(state.lowNotifiedAt) {
                    alerts.append(SensorAlarmAlert(kind: .low, reading: reading))
                    state.lowNotifiedAt = now
                }
            } else if mmol >= settings.lowMmol + SensorAlarmSettings.hysteresisMmol {
                state.lowNotifiedAt = nil
            }
        }
        if settings.highEnabled {
            if mmol > settings.highMmol {
                if due(state.highNotifiedAt) {
                    alerts.append(SensorAlarmAlert(kind: .high, reading: reading))
                    state.highNotifiedAt = now
                }
            } else if mmol <= settings.highMmol - SensorAlarmSettings.hysteresisMmol {
                state.highNotifiedAt = nil
            }
        }
        return (alerts, state)
    }

    /// When the signal-loss notification should fire: N minutes after the
    /// last reading. nil = nothing to schedule (off, not paired, or already past).
    static func signalLossDate(lastReading: Date?, settings: SensorAlarmSettings,
                               isPaired: Bool, now: Date) -> Date? {
        guard settings.signalLossEnabled, isPaired, let lastReading else { return nil }
        let due = lastReading.addingTimeInterval(TimeInterval(settings.signalLossMinutes * 60))
        return due > now ? due : nil
    }

    static func content(for alert: SensorAlarmAlert, trend: SensorStats.Trend?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let value = SensorStats.display(alert.reading)
        let arrow = trend.map { " \($0.arrow)" } ?? ""
        let time = alert.reading.date.formatted(date: .omitted, time: .shortened)
        switch alert.kind {
        case .low:
            content.title = String(localized: "Низкая глюкоза (сенсор)")
            content.body = String(localized: "\(value) ммоль/л\(arrow) в \(time). Проверьте глюкометром.")
        case .high:
            content.title = String(localized: "Высокая глюкоза (сенсор)")
            content.body = String(localized: "\(value) ммоль/л\(arrow) в \(time). Проверьте глюкометром.")
        case .signalLoss:
            break
        }
        decorate(content)
        return content
    }

    static func signalLossContent(lastReading: Date, minutes: Int) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Нет данных с сенсора")
        content.body = String(localized: "Нет показаний \(minutes) мин (последнее в \(lastReading.formatted(date: .omitted, time: .shortened))). Держите iPhone рядом с сенсором и откройте GlucoDiary.")
        decorate(content)
        return content
    }

    private static func decorate(_ content: UNMutableNotificationContent) {
        content.sound = .default
        content.threadIdentifier = "sensor-alarms"
        // Passes through Focus when "Срочные уведомления" are allowed; without
        // the entitlement iOS delivers it as a normal notification.
        content.interruptionLevel = .timeSensitive
    }
}

/// Connects alarms to SensorManager. Runs also when iOS wakes the app in the
/// background for Bluetooth, because readings arrive through the same path.
@MainActor
final class SensorAlarmManager: ObservableObject {
    static let shared = SensorAlarmManager(sensor: .shared)

    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var signalLossDue: Date?
    @Published private(set) var error: String?

    private let sensor: SensorManager
    private let center: UNUserNotificationCenter
    private let defaults: UserDefaults
    private var cancellables: Set<AnyCancellable> = []
    private static let stateKey = "sensorAlarmState"

    init(sensor: SensorManager, center: UNUserNotificationCenter = .current(), defaults: UserDefaults = .standard) {
        self.sensor = sensor
        self.center = center
        self.defaults = defaults
    }

    func start() {
        sensor.onNewReadings = { [weak self] added in self?.received(added) }
        // Disconnecting the sensor cancels the signal-loss notification.
        sensor.$info.map { $0?.serial }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.reschedule() }
            .store(in: &cancellables)
        reschedule()
    }

    var settings: SensorAlarmSettings { .load(defaults) }

    private var state: SensorAlarmState {
        get {
            defaults.data(forKey: Self.stateKey)
                .flatMap { try? JSONDecoder().decode(SensorAlarmState.self, from: $0) } ?? SensorAlarmState()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.stateKey) }
    }

    /// Called from Settings after any alarm setting changed.
    func settingsChanged() {
        let settings = settings
        if settings.anyEnabled { requestAuthorizationIfNeeded() }
        if !settings.lowEnabled { center.removeDeliveredNotifications(withIdentifiers: [SensorAlarmKind.low.identifier]) }
        if !settings.highEnabled { center.removeDeliveredNotifications(withIdentifiers: [SensorAlarmKind.high.identifier]) }
        evaluate(newest: sensor.store.latest)
        reschedule()
    }

    func refreshAuthorization() {
        Task { authorization = await center.notificationSettings().authorizationStatus }
    }

    private func requestAuthorizationIfNeeded() {
        Task {
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            authorization = await center.notificationSettings().authorizationStatus
        }
    }

    private func received(_ added: [SensorReading]) {
        evaluate(newest: added.max { $0.date < $1.date })
        reschedule()
    }

    private func evaluate(newest: SensorReading?) {
        let now = Date.now
        let result = SensorAlarmEvaluator.evaluate(newest: newest, settings: settings, state: state, now: now)
        state = result.state
        for alert in result.alerts {
            let recent = sensor.store.readings(from: alert.reading.date.addingTimeInterval(-16 * 60),
                                               to: alert.reading.date.addingTimeInterval(1))
            let content = SensorAlarmEvaluator.content(for: alert, trend: SensorStats.trend(recent, now: now))
            // Same identifier per kind: a repeat replaces the older banner.
            let request = UNNotificationRequest(identifier: alert.kind.identifier, content: content, trigger: nil)
            center.add(request) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.error = String(localized: "Тревога не показана: \(error.localizedDescription)") }
            }
        }
    }

    /// The signal-loss alarm is a notification scheduled N minutes after the
    /// last reading and moved forward by every new reading. iOS delivers it
    /// even if the app is suspended or closed.
    private func reschedule() {
        let id = SensorAlarmKind.signalLoss.identifier
        let settings = settings
        let last = sensor.store.latest
        let due = SensorAlarmEvaluator.signalLossDate(lastReading: last?.date, settings: settings,
                                                      isPaired: sensor.info != nil, now: .now)
        center.removePendingNotificationRequests(withIdentifiers: [id])
        if due == nil || last.map({ Date.now.timeIntervalSince($0.date) < 60 }) == true {
            // Data is flowing again (or the alarm is off): remove an old banner.
            center.removeDeliveredNotifications(withIdentifiers: [id])
        }
        signalLossDue = due
        guard let due, let last else { return }
        let content = SensorAlarmEvaluator.signalLossContent(lastReading: last.date, minutes: settings.signalLossMinutes)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, due.timeIntervalSinceNow), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.error = String(localized: "Тревога потери сигнала не запланирована: \(error.localizedDescription)") }
        }
    }
}
