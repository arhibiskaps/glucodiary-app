import XCTest
@testable import GlucoDiary

/// Alarm decisions. Values here are test inputs for threshold logic, not
/// sensor recordings.
final class SensorAlarmTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(mmol: Double, minutesAgo: Double = 0, minute: Int = 1000) -> SensorReading {
        SensorReading(date: now.addingTimeInterval(-minutesAgo * 60), mgdl: mmol * SensorUnits.mgdlPerMmol,
                      serial: "TEST", sensorMinute: minute, source: "test")
    }

    private func settings(low: Bool = true, high: Bool = true, repeatMinutes: Int = 30) -> SensorAlarmSettings {
        var s = SensorAlarmSettings()
        s.lowEnabled = low
        s.highEnabled = high
        s.repeatMinutes = repeatMinutes
        return s
    }

    func testEverythingIsOffByDefault() {
        let defaults = UserDefaults(suiteName: "alarm-test-\(UUID().uuidString)")!
        let s = SensorAlarmSettings.load(defaults)
        XCTAssertFalse(s.lowEnabled || s.highEnabled || s.signalLossEnabled)
        XCTAssertEqual(s.signalLossMinutes, 20)
        XCTAssertEqual(s.lowMmol, RangeSettings.defaultLow)
        XCTAssertEqual(s.highMmol, RangeSettings.defaultHigh)
        let result = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 2.5), settings: s,
                                                   state: SensorAlarmState(), now: now)
        XCTAssertTrue(result.alerts.isEmpty)
        XCTAssertNil(SensorAlarmEvaluator.signalLossDate(lastReading: now, settings: s, isPaired: true, now: now))
    }

    func testLowAndHighFireOnFreshReadings() {
        let low = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3.5), settings: settings(),
                                                state: SensorAlarmState(), now: now)
        XCTAssertEqual(low.alerts.map(\.kind), [.low])
        XCTAssertEqual(low.state.lowNotifiedAt, now)

        // Like the reports, a value on the boundary is in range.
        for value in [3.9, 10.0] {
            XCTAssertTrue(SensorAlarmEvaluator.evaluate(newest: reading(mmol: value), settings: settings(),
                                                        state: SensorAlarmState(), now: now).alerts.isEmpty)
        }

        let high = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 15), settings: settings(),
                                                 state: SensorAlarmState(), now: now)
        XCTAssertEqual(high.alerts.map(\.kind), [.high])

        let normal = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 6), settings: settings(),
                                                   state: SensorAlarmState(), now: now)
        XCTAssertTrue(normal.alerts.isEmpty)
    }

    func testOnlyEnabledAlarmFires() {
        let result = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3), settings: settings(low: false),
                                                   state: SensorAlarmState(lowNotifiedAt: now), now: now)
        XCTAssertTrue(result.alerts.isEmpty)
        XCTAssertNil(result.state.lowNotifiedAt, "turning an alarm off ends its episode")
    }

    func testOldReadingsNeverAlarm() {
        // NFC backfill or catch-up after a gap.
        let result = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 2.8, minutesAgo: 6), settings: settings(),
                                                   state: SensorAlarmState(), now: now)
        XCTAssertTrue(result.alerts.isEmpty)
        XCTAssertTrue(SensorAlarmEvaluator.evaluate(newest: nil, settings: settings(),
                                                    state: SensorAlarmState(), now: now).alerts.isEmpty)
    }

    func testRepeatInterval() {
        let state = SensorAlarmState(lowNotifiedAt: now.addingTimeInterval(-10 * 60))
        XCTAssertTrue(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3.2), settings: settings(),
                                                    state: state, now: now).alerts.isEmpty, "not again after 10 min")
        let later = SensorAlarmState(lowNotifiedAt: now.addingTimeInterval(-30 * 60))
        XCTAssertEqual(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3.2), settings: settings(),
                                                     state: later, now: now).alerts.map(\.kind), [.low])
        let never = SensorAlarmState(lowNotifiedAt: now.addingTimeInterval(-5 * 3600))
        XCTAssertTrue(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3.2), settings: settings(repeatMinutes: 0),
                                                    state: never, now: now).alerts.isEmpty, "\"Не повторять\"")
    }

    func testEpisodeEndsOnlyPastHysteresis() {
        let state = SensorAlarmState(lowNotifiedAt: now.addingTimeInterval(-60))
        // 4,0 is above 3,9 but within 0,3: still the same episode.
        let hovering = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 4.0), settings: settings(), state: state, now: now)
        XCTAssertEqual(hovering.state.lowNotifiedAt, state.lowNotifiedAt)
        let back = SensorAlarmEvaluator.evaluate(newest: reading(mmol: 4.3), settings: settings(), state: state, now: now)
        XCTAssertNil(back.state.lowNotifiedAt)
        // A new low after recovery alarms immediately.
        XCTAssertEqual(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 3.6), settings: settings(),
                                                     state: back.state, now: now).alerts.map(\.kind), [.low])
    }

    func testSignalLossSchedule() {
        var s = SensorAlarmSettings()
        s.signalLossEnabled = true
        s.signalLossMinutes = 20
        let last = now.addingTimeInterval(-5 * 60)
        XCTAssertEqual(SensorAlarmEvaluator.signalLossDate(lastReading: last, settings: s, isPaired: true, now: now),
                       last.addingTimeInterval(20 * 60))
        XCTAssertNil(SensorAlarmEvaluator.signalLossDate(lastReading: last, settings: s, isPaired: false, now: now))
        XCTAssertNil(SensorAlarmEvaluator.signalLossDate(lastReading: nil, settings: s, isPaired: true, now: now))
        XCTAssertNil(SensorAlarmEvaluator.signalLossDate(lastReading: now.addingTimeInterval(-25 * 60), settings: s,
                                                         isPaired: true, now: now), "already past: not replayed")
    }

    func testNotificationTextHasNoDoseAdviceAndOwnIdentifiers() {
        let texts = [
            SensorAlarmEvaluator.content(for: SensorAlarmAlert(kind: .low, reading: reading(mmol: 3.4)), trend: .falling),
            SensorAlarmEvaluator.content(for: SensorAlarmAlert(kind: .high, reading: reading(mmol: 30)), trend: nil),
            SensorAlarmEvaluator.signalLossContent(lastReading: now, minutes: 20)
        ].map { $0.title + " " + $0.body }
        XCTAssertTrue(texts[0].contains("3,4"))
        XCTAssertTrue(texts[1].contains("> 27,8"))
        for text in texts {
            for word in ["инсулин", "ед.", "доз", "ХЕ", "съешьте", "введите"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(word) in \(text)")
            }
        }
        XCTAssertTrue(texts[0].contains("глюкометр") && texts[1].contains("глюкометр"))

        let ids = SensorAlarmKind.allCases.map(\.identifier)
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertFalse(ids.contains(ReminderPlan.identifier))
        XCTAssertEqual(ReminderPlan.identifier, "GlucoDiary.three-hour-reminder")
        XCTAssertTrue(ids.allSatisfy(SensorAlarmKind.isAlarm))
        XCTAssertFalse(SensorAlarmKind.isAlarm(ReminderPlan.identifier))
    }

    func testThresholdsComeFromTheGlucoseRange() {
        let defaults = UserDefaults(suiteName: "alarm-range-\(UUID().uuidString)")!
        defaults.set(4.5, forKey: RangeSettings.lowKey)
        defaults.set(8.0, forKey: RangeSettings.highKey)
        defaults.set(true, forKey: SensorAlarmSettings.Key.lowEnabled)
        defaults.set(true, forKey: SensorAlarmSettings.Key.highEnabled)
        let s = SensorAlarmSettings.load(defaults)
        XCTAssertEqual(s.lowMmol, 4.5)
        XCTAssertEqual(s.highMmol, 8.0)
        XCTAssertEqual(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 4.4), settings: s,
                                                     state: SensorAlarmState(), now: now).alerts.map(\.kind), [.low])
        XCTAssertEqual(SensorAlarmEvaluator.evaluate(newest: reading(mmol: 8.1), settings: s,
                                                     state: SensorAlarmState(), now: now).alerts.map(\.kind), [.high])
    }
}
