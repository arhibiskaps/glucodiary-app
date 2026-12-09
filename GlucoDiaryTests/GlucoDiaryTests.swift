import XCTest
import SwiftUI
import UIKit
import UserNotifications
@testable import GlucoDiary

final class GlucoDiaryTests: XCTestCase {
    private func entry(glucose: Double? = 5.5, carbs: Double? = nil,
                       insulin: Double? = nil, date: Date = .now,
                       note: String = "") -> DiaryEntry {
        DiaryEntry(date: date, glucose: glucose, breadUnits: carbs, insulin: insulin,
                   insulinKind: .rapid, context: .unspecified, note: note)
    }

    func testDecimalCommaAndPoint() {
        XCTAssertEqual(NumberInput.parse(" 5,5 "), 5.5)
        XCTAssertEqual(NumberInput.parse("5.5"), 5.5)
        XCTAssertEqual(NumberInput.parse("0"), 0)
        XCTAssertEqual(NumberInput.parse(NumberInput.editable(0.000001, locale: Locale(identifier: "ru_RU"))), 0.000001)
        XCTAssertEqual(NumberInput.parse(NumberInput.editable(0.000001, locale: Locale(identifier: "en_US"))), 0.000001)
        XCTAssertEqual(NumberInput.display(0.025, locale: Locale(identifier: "ru_RU")), "0,025")
        XCTAssertEqual(NumberInput.display(0.025, locale: Locale(identifier: "en_US")), "0.025")
        XCTAssertNil(NumberInput.parse("0,0000001"))
        for text in ["", "-2", "1,2.3", "NaN", "inf", "1e6", "2,", "a", "1 000"] {
            XCTAssertNil(NumberInput.parse(text), text)
        }
    }

    func testMissingAndZeroAreDifferent() {
        XCTAssertFalse(entry(glucose: nil).isValid)
        XCTAssertFalse(entry(glucose: 0).isValid)
        XCTAssertFalse(entry(glucose: .infinity).isValid)
        XCTAssertFalse(entry(glucose: 1_000_001).isValid)
        XCTAssertFalse(entry(insulin: -1).isValid)
        XCTAssertTrue(entry(glucose: nil, carbs: 0).isValid)
        XCTAssertTrue(entry(glucose: nil, insulin: 0).isValid)
        XCTAssertNil(DiaryStats.mean([entry(glucose: nil, carbs: 2)]))
    }

    func testMeanExcludesMissingValues() {
        let records = [entry(glucose: 4), entry(glucose: 8), entry(glucose: nil, carbs: 2)]
        XCTAssertEqual(DiaryStats.mean(records), 6)
    }

    func testMeanBreadUnitsCountsOnlyMeals() {
        let records = [
            entry(glucose: nil, carbs: 2),
            entry(glucose: nil, carbs: 4),
            entry(glucose: 6),
            entry(glucose: nil, insulin: 3),
            entry(glucose: nil, carbs: 0)
        ]
        XCTAssertEqual(DiaryStats.meanBreadUnits(records), 3)
        XCTAssertNil(DiaryStats.meanBreadUnits([entry(), entry(carbs: 0)]))
    }

    func testStreakCountsDistinctDaysAndAllowsTodayPending() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: now))
        let future = now.addingTimeInterval(86_400)
        let pending = [entry(date: yesterday), entry(date: yesterday), entry(date: earlier)]
        XCTAssertEqual(DiaryStats.streak(pending, now: now, calendar: calendar), 2)
        XCTAssertEqual(DiaryStats.streak(pending + [entry(date: now)], now: now, calendar: calendar), 3)
        XCTAssertEqual(DiaryStats.streak([entry(date: earlier)], now: now, calendar: calendar), 0)
        XCTAssertEqual(DiaryStats.streak([entry(date: future)], now: now, calendar: calendar), 0)
        XCTAssertEqual(DiaryStats.streak([], now: now, calendar: calendar), 0)
    }

    func testStreakUsesCalendarDaysAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 30, hour: 12)))
        let dates = try (0...2).map { offset in
            try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: now))
        }
        let records = dates.map { entry(date: $0) }
        XCTAssertEqual(DiaryStats.streak(records, now: now, calendar: calendar), 3)
    }

    func testElapsedAndLatestEntry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(DiaryStats.elapsed(since: now.addingTimeInterval(-10_801), now: now), "03:00:01")
        XCTAssertEqual(DiaryStats.elapsed(since: now.addingTimeInterval(-90_061), now: now), "1 дн. 01:01:01")
        XCTAssertEqual(DiaryStats.elapsed(since: now.addingTimeInterval(60), now: now), "00:00:00")
        let records = [entry(date: now.addingTimeInterval(-7200)),
                       entry(date: now.addingTimeInterval(-60)),
                       entry(date: now.addingTimeInterval(60))]
        XCTAssertEqual(DiaryStats.latestDate(records, now: now), now.addingTimeInterval(-60))
        XCTAssertNil(DiaryStats.latestDate([], now: now))
    }

    func testReminderIsExactlyThreeHoursAfterLatestRecord() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ReminderPlan.interval, 10_800)
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate: now, now: now),
                       now.addingTimeInterval(10_800))
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate: now.addingTimeInterval(-7_200), now: now),
                       now.addingTimeInterval(3_600))
    }

    func testReminderDoesNotReplayExpiredOrFutureRecords() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(ReminderPlan.nextDate(lastEntryDate: nil, now: now))
        XCTAssertNil(ReminderPlan.nextDate(lastEntryDate: now.addingTimeInterval(-10_800), now: now))
        XCTAssertNil(ReminderPlan.nextDate(lastEntryDate: now.addingTimeInterval(-20_000), now: now))
        XCTAssertNil(ReminderPlan.nextDate(lastEntryDate: now.addingTimeInterval(60), now: now))
    }

    func testReminderFollowsMostRecentEventNotHistoricalInsertion() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let latest = entry(date: now.addingTimeInterval(-100))
        let historical = entry(date: now.addingTimeInterval(-8_000))
        let first = DiaryStats.latestDate([latest], now: now)
        let second = DiaryStats.latestDate([latest, historical], now: now)
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate: first, now: now),
                       ReminderPlan.nextDate(lastEntryDate: second, now: now))
        let newer = entry(date: now)
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate:
            DiaryStats.latestDate([latest, historical, newer], now: now), now: now),
                       now.addingTimeInterval(10_800))
    }

    func testReminderDeletionRevertsToRemainingRecordOrCancels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let remaining = entry(date: now.addingTimeInterval(-9_000))
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate:
            DiaryStats.latestDate([remaining], now: now), now: now), now.addingTimeInterval(1_800))
        XCTAssertNil(ReminderPlan.nextDate(lastEntryDate:
            DiaryStats.latestDate([], now: now), now: now))
    }

    @MainActor
    func testNotificationIsOneShotPrivateAndUsesStableIdentifier() throws {
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let request = ReminderManager.request(due: due, delay: 10_800)
        let replacement = ReminderManager.request(due: due.addingTimeInterval(60), delay: 10_860)
        XCTAssertEqual(request.identifier, replacement.identifier)
        XCTAssertEqual(request.identifier, ReminderPlan.identifier)
        let trigger = try XCTUnwrap(request.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.timeInterval, 10_800)
        XCTAssertEqual(request.content.title, "Прошло 3 часа")
        XCTAssertEqual(request.content.userInfo.count, 1)
        XCTAssertEqual(request.content.userInfo["dueAt"] as? Double, due.timeIntervalSince1970)
        XCTAssertNotNil(request.content.sound)
        XCTAssertNil(request.content.badge)
    }

    func testOutsideRangeIncludesLowAndHighButNotBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 13)))
        let records = [3.8, 3.9, 10.0, 10.1, 12.0].map { entry(glucose: $0, date: date) }
        let result = DiaryStats.outsideRange(records, low: 3.9, high: 10, calendar: calendar)
        XCTAssertEqual(result.count, 8)
        XCTAssertEqual(result[4].below, 1)
        XCTAssertEqual(result[4].above, 2)
        XCTAssertEqual(result[0].below, 0)
        XCTAssertEqual(result[0].above, 0)
    }

    @MainActor
    func testNativeNumericBindingsAreIndependent() {
        var glucose = ""
        var carbs = ""
        var insulin = ""
        let g = NativeDecimalField(text: Binding(get: { glucose }, set: { glucose = $0 }),
                                   placeholder: "", label: "Глюкоза", identifier: "entry.glucose")
            .makeCoordinator()
        let c = NativeDecimalField(text: Binding(get: { carbs }, set: { carbs = $0 }),
                                   placeholder: "", label: "ХЕ", identifier: "entry.breadUnits")
            .makeCoordinator()
        let i = NativeDecimalField(text: Binding(get: { insulin }, set: { insulin = $0 }),
                                   placeholder: "", label: "Инсулин", identifier: "entry.insulin")
            .makeCoordinator()
        let field = UITextField()
        field.text = "5,5"
        g.changed(field)
        field.text = "2,"
        c.changed(field)
        XCTAssertEqual(carbs, "2,") // Editing state must not be rejected.
        field.text = "2,5"
        c.changed(field)
        field.text = "0,025"
        i.changed(field)
        XCTAssertEqual(glucose, "5,5")
        XCTAssertEqual(carbs, "2,5")
        XCTAssertEqual(insulin, "0,025")
        field.text = ""
        c.changed(field)
        XCTAssertEqual(carbs, "")
        XCTAssertEqual(insulin, "0,025")
    }

    func testRangeBoundariesAreInclusive() {
        let records = [3.8, 3.9, 10.0, 10.1].map { entry(glucose: $0) }
        let result = DiaryStats.distribution(records, low: 3.9, high: 10)
        XCTAssertEqual(result.map(\.count), [1, 2, 1])
        XCTAssertEqual(result.map(\.percent), [25, 50, 25])
    }

    func testPeriodAndCoverage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 12)))
        let start = DiaryStats.periodStart(ending: end, days: 7, calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: start), 19)
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)))
        let records = [entry(date: start), entry(date: start.addingTimeInterval(-1)),
                       entry(date: end), entry(date: nextDay)]
        let filtered = DiaryStats.entries(records, ending: end, days: 7, calendar: calendar)
        XCTAssertEqual(filtered.count, 2)
        XCTAssertEqual(DiaryStats.coverage(filtered, calendar: calendar), 2)
    }

    func testBucketsKeepMissingIntervalsEmpty() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 13)))
        let result = DiaryStats.buckets([entry(glucose: 6, date: date)], calendar: calendar)
        XCTAssertEqual(result.count, 8)
        XCTAssertEqual(result[4].mean, 6)
        XCTAssertNil(result[0].mean)
    }

    func testCSVPreservesMultilineAndGuardsFormulas() {
        XCTAssertEqual(CSVExport.cell("=1+1"), "\"'=1+1\"")
        XCTAssertEqual(CSVExport.cell("  @test"), "\"'  @test\"")
        XCTAssertEqual(CSVExport.cell("a\"b;\nc"), "\"a\"\"b;\nc\"")
        let csv = CSVExport.make([entry(glucose: nil, carbs: 2, note: "Заметка")])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("Заметка"))
    }

    func testMedicationDateKeyAndValidation() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var local = utc
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 7_200))
        let date = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 23)))
        XCTAssertEqual(MedicationDay.key(for: date, calendar: utc), "2026-10-02")
        XCTAssertEqual(MedicationDay.key(for: date, calendar: local), "2026-10-03")
        XCTAssertTrue(MedicationDay(dayKey: "2026-10-02").isValid)
        XCTAssertFalse(MedicationDay(dayKey: "2026-02-30").isValid)
        XCTAssertFalse(MedicationDay(dayKey: "2026-13-01").isValid)
        XCTAssertFalse(MedicationDay(dayKey: "not-a-date").isValid)
    }

    @MainActor
    func testMedicationSlotsAndDaysPersistIndependently() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("medication-v1.json")
        let store = MedicationStore(fileURL: url)
        let now = Date.now
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now))
        try store.setTaken(true, slot: .daytime, date: now, now: now)
        XCTAssertEqual(store.day(for: now)?.markedAt(.daytime), now)
        XCTAssertNil(store.day(for: now)?.markedAt(.bedtime))
        try store.setTaken(true, slot: .bedtime, date: now, now: now)
        try store.setTaken(true, slot: .bedtime, date: yesterday, now: now)
        let loaded = MedicationStore(fileURL: url)
        XCTAssertNil(loaded.loadError)
        XCTAssertEqual(loaded.days.count, 2)
        XCTAssertEqual(loaded.day(for: now)?.markedAt(.bedtime), now)
        XCTAssertNil(loaded.day(for: yesterday)?.markedAt(.daytime))
        XCTAssertEqual(loaded.day(for: yesterday)?.markedAt(.bedtime), now)
    }

    @MainActor
    func testMedicationDoubleMarkIsIdempotentAndUnmarkPersists() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("medication-v1.json")
        let store = MedicationStore(fileURL: url)
        let now = Date.now
        try store.setTaken(true, slot: .daytime, date: now, now: now)
        try store.setTaken(true, slot: .daytime, date: now, now: now.addingTimeInterval(60))
        XCTAssertEqual(store.days.count, 1)
        XCTAssertEqual(store.day(for: now)?.markedAt(.daytime), now)
        try store.setTaken(true, slot: .bedtime, date: now, now: now)
        try store.setTaken(false, slot: .daytime, date: now, now: now)
        XCTAssertNil(MedicationStore(fileURL: url).day(for: now)?.markedAt(.daytime))
        XCTAssertNotNil(MedicationStore(fileURL: url).day(for: now)?.markedAt(.bedtime))
        try store.setTaken(false, slot: .bedtime, date: now, now: now)
        XCTAssertTrue(MedicationStore(fileURL: url).days.isEmpty)
    }

    @MainActor
    func testMedicationCorruptArchiveIsNotOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("medication-v1.json")
        let original = Data("invalid".utf8)
        try original.write(to: url)
        let store = MedicationStore(fileURL: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try store.setTaken(true, slot: .daytime, date: .now))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor
    func testMedicationRejectsFutureDays() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        let now = Date.now
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        XCTAssertThrowsError(try store.setTaken(true, slot: .bedtime, date: tomorrow, now: now))
        XCTAssertTrue(store.days.isEmpty)
    }

    @MainActor
    func testMedicationDoesNotChangeDiaryOrReminderDate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let diaryURL = folder.appendingPathComponent("diary-v1.json")
        let diary = DiaryStore(fileURL: diaryURL)
        let medications = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        let now = Date.now
        let record = entry(date: now.addingTimeInterval(-60))
        try diary.save(record)
        let original = try Data(contentsOf: diaryURL)
        let due = ReminderPlan.nextDate(lastEntryDate: DiaryStats.latestDate(diary.entries, now: now), now: now)
        try medications.setTaken(true, slot: .daytime, date: now, now: now)
        XCTAssertEqual(try Data(contentsOf: diaryURL), original)
        XCTAssertEqual(DiaryStore(fileURL: diaryURL).entries, [record])
        XCTAssertEqual(ReminderPlan.nextDate(lastEntryDate:
            DiaryStats.latestDate(diary.entries, now: now), now: now), due)
    }

    @MainActor
    func testStorePersistsEditsAndDeletion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("diary.json")
        let store = DiaryStore(fileURL: url)
        var record = entry()
        try store.save(record)
        XCTAssertEqual(DiaryStore(fileURL: url).entries, [record])
        record.glucose = 7
        try store.save(record)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(DiaryStore(fileURL: url).entries.first?.glucose, 7)
        try store.delete(record)
        XCTAssertTrue(DiaryStore(fileURL: url).entries.isEmpty)
    }

    @MainActor
    func testCorruptArchiveIsNeverOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("diary.json")
        let original = Data("invalid json".utf8)
        try original.write(to: url)
        let store = DiaryStore(fileURL: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try store.save(entry()))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    // MARK: - 1.4 fixes

    private func tempFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    /// Exact shape of a file written by 1.3: version 1, Russian enum text.
    private let legacyArchive = """
    {
      "entries" : [
        {
          "breadUnits" : 2,
          "context" : "До еды",
          "date" : 780000000,
          "glucose" : 5.5,
          "id" : "11111111-2222-3333-4444-555555555555",
          "insulin" : 1.5,
          "insulinKind" : "Базальный / длительный",
          "note" : "старая запись"
        }
      ],
      "version" : 1
    }
    """

    @MainActor
    func testLegacyArchiveLoadsAndIsRewrittenWithStableKeys() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("diary.json")
        try Data(legacyArchive.utf8).write(to: url)

        let store = DiaryStore(fileURL: url)
        XCTAssertNil(store.loadError)
        let loaded = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(loaded.context, .beforeMeal)
        XCTAssertEqual(loaded.insulinKind, .basal)
        XCTAssertEqual(loaded.note, "старая запись")

        try store.save(entry(glucose: 6))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\" : 3"))
        XCTAssertTrue(text.contains("\"beforeMeal\""))
        XCTAssertTrue(text.contains("\"basal\""))
        XCTAssertFalse(text.contains("До еды"))
        XCTAssertEqual(DiaryStore(fileURL: url).entries.count, 2)
    }

    func testDisplayTitlesAreNotPersisted() throws {
        let data = try JSONEncoder().encode([MealContext.afterMeal])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"afterMeal\"]")
        XCTAssertEqual(MealContext.afterMeal.title, "После еды")
        XCTAssertThrowsError(try JSONDecoder().decode([InsulinKind].self, from: Data("[\"unknown\"]".utf8)))
    }

    @MainActor
    func testNewerArchiveVersionIsRejectedAndNotOverwritten() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("diary.json")
        let original = Data(#"{"version": 4, "entries": [], "somethingNew": true}"#.utf8)
        try original.write(to: url)
        let store = DiaryStore(fileURL: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try DiaryStore.decode(original)) { error in
            XCTAssertEqual(error as? StorageError, .unsupportedVersion)
        }
        XCTAssertThrowsError(try store.save(entry()))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testCSVIsEnglishWithDecimalPointAndCommas() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = Date(timeIntervalSince1970: 1_796_000_000) // 2026-11-30 00:53:20 UTC
        let csv = CSVExport.make([entry(glucose: 5.5, carbs: 2.25, insulin: 10, date: date)], timeZone: utc)
        let lines = csv.dropFirst().components(separatedBy: "\r\n")
        XCTAssertEqual(lines.first, CSVExport.header.map(CSVExport.cell).joined(separator: ","))
        XCTAssertTrue(lines[1].hasPrefix("\"entry\","))
        XCTAssertTrue(lines[1].contains("\"2026-11-30\",\"00:53\",\"5.5\",\"99\",\"2.25\",\"\",\"10\",\"Rapid / short-acting\",\"\""))
        XCTAssertFalse(csv.contains("5,5"))
        XCTAssertEqual(CSVExport.number(0.000001), "0.000001")
        XCTAssertEqual(CSVExport.number(1_000_000), "1000000")
    }

    func testMgdlIsDisplayOnlyAndRoundTrips() {
        XCTAssertEqual(GlucoseUnit.mgdl.display(5.5), "99")
        XCTAssertEqual(GlucoseUnit.mgdl.display(3.9, digits: 1), "70")
        XCTAssertEqual(GlucoseUnit.mgdl.display(10, digits: 1), "180")
        XCTAssertEqual(GlucoseUnit.mmol.display(5.5), NumberInput.display(5.5))
        // Typed mg/dL is stored as mmol/L and shows the same whole number again.
        for typed in [40.0, 70, 99, 100, 120, 180, 250, 400] {
            let stored = GlucoseUnit.mgdl.mmol(typed)
            XCTAssertEqual(GlucoseUnit.mgdl.editable(stored), NumberInput.editable(typed))
        }
    }

    @MainActor
    func testGramsAreSavedAsTypedAndOldFilesStillLoad() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("diary.json")
        var record = entry(glucose: nil)
        record.carbGrams = 45
        XCTAssertTrue(record.isValid)
        let store = DiaryStore(fileURL: url)
        try store.save(record)
        XCTAssertEqual(DiaryStore(fileURL: url).entries.first?.carbGrams, 45)
        XCTAssertNil(DiaryStore(fileURL: url).entries.first?.breadUnits)
        // A 1.0 file (version 2, no grams) still loads; grams stay empty.
        let old = try DiaryStore.decode(Data(#"{"version":2,"entries":[{"id":"6D3A1C5E-0000-4000-8000-000000000001","date":786000000,"breadUnits":3,"insulinKind":"rapid","context":"unspecified","note":""}]}"#.utf8))
        XCTAssertEqual(old.first?.breadUnits, 3)
        XCTAssertNil(old.first?.carbGrams)
        XCTAssertEqual(DiaryStats.meanCarbs([record] + old, unit: .grams), 45)
        XCTAssertEqual(DiaryStats.meanCarbs([record] + old, unit: .breadUnits), 3)
        var big = entry(glucose: nil)
        big.carbGrams = 450
        XCTAssertNotNil(Plausibility.warning(for: big))
    }

    func testCSVHasGramsColumn() throws {
        var record = entry(glucose: nil, date: Date(timeIntervalSince1970: 1_796_000_000))
        record.carbGrams = 42.5
        let csv = CSVExport.make([record], timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 0)))
        XCTAssertTrue(csv.contains("\"\",\"\",\"\",\"42.5\""))
    }

    func testCSVAddsPillRowsWithSlotNames() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let markedAt = Date(timeIntervalSince1970: 1_796_100_000)
        var day = MedicationDay(dayKey: "2026-11-29")
        day.set(.morning, markedAt: markedAt)
        var slots = MedicationSlotSetting.defaults
        slots[0].enabled = true
        slots[0].name = "Метформин"
        let csv = CSVExport.make([entry(date: markedAt.addingTimeInterval(-60))],
                                 medication: MedicationArchive(slots: slots, days: [day]), timeZone: utc)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[2].hasPrefix("\"pill\",\"\","))
        XCTAssertTrue(lines[2].hasSuffix("\"Метформин\""))
        XCTAssertTrue(lines[2].contains("\"2026-11-29\""))
    }

    func testMedicationVersion1MigratesToFourSlots() throws {
        let json = """
        {"version":1,"days":[{"dayKey":"2026-11-30","daytimeMarkedAt":786000000,"bedtimeMarkedAt":786010000},
                             {"dayKey":"2026-11-29","bedtimeMarkedAt":785920000}]}
        """
        let archive = try MedicationArchive.decode(Data(json.utf8))
        XCTAssertEqual(archive.slots, MedicationSlotSetting.defaults)
        XCTAssertEqual(archive.slots.filter(\.enabled).map(\.slot), [.daytime, .bedtime])
        XCTAssertEqual(archive.days.map(\.dayKey), ["2026-11-30", "2026-11-29"])
        XCTAssertEqual(archive.days[0].markedAt(.daytime), Date(timeIntervalSinceReferenceDate: 786000000))
        XCTAssertEqual(archive.days[0].markedAt(.bedtime), Date(timeIntervalSinceReferenceDate: 786010000))
        XCTAssertNil(archive.days[1].markedAt(.daytime))
        XCTAssertEqual(try MedicationArchive.decode(archive.encoded()), archive)
        XCTAssertThrowsError(try MedicationArchive.decode(Data(#"{"version":3,"days":[]}"#.utf8))) {
            XCTAssertEqual($0 as? StorageError, .unsupportedVersion)
        }
    }

    @MainActor
    func testVersion1PillFileIsReadAndRewrittenOnlyOnChange() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("medication-v1.json")
        let original = Data(#"{"version":1,"days":[{"dayKey":"2026-11-30","daytimeMarkedAt":786000000}]}"#.utf8)
        try original.write(to: url)
        let store = MedicationStore(fileURL: url)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.days.first?.markedAt(.daytime), Date(timeIntervalSinceReferenceDate: 786000000))
        XCTAssertEqual(try Data(contentsOf: url), original)
        try store.setTaken(true, slot: .evening, date: .now)
        let reloaded = MedicationStore(fileURL: url)
        XCTAssertEqual(reloaded.days.count, 2)
        XCTAssertEqual(reloaded.days.last?.markedAt(.daytime), Date(timeIntervalSinceReferenceDate: 786000000))
    }

    @MainActor
    func testSlotSettingsPersistAndKeepOneShown() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("medication-v1.json")
        let store = MedicationStore(fileURL: url)
        try store.setEnabled(true, slot: .morning)
        try store.rename(.morning, to: "  Витамин D  ")
        try store.rename(.bedtime, to: String(repeating: "я", count: 50))
        try store.setEnabled(false, slot: .daytime)
        let loaded = MedicationStore(fileURL: url)
        XCTAssertEqual(loaded.enabledSlots.map(\.slot), [.morning, .bedtime])
        XCTAssertEqual(loaded.enabledSlots.first?.title, "Витамин D")
        XCTAssertEqual(loaded.enabledSlots.last?.title.count, MedicationSlotSetting.maxNameLength)
        try store.rename(.morning, to: "   ")
        XCTAssertEqual(store.enabledSlots.first?.title, "Утром")
        try store.setEnabled(false, slot: .morning)
        XCTAssertThrowsError(try store.setEnabled(false, slot: .bedtime))
        XCTAssertEqual(MedicationStore(fileURL: url).enabledSlots.map(\.slot), [.bedtime])
    }

    @MainActor
    func testHiddenSlotKeepsItsMarks() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("medication-v1.json")
        let store = MedicationStore(fileURL: url)
        try store.setTaken(true, slot: .daytime, date: .now)
        try store.setEnabled(false, slot: .daytime)
        XCTAssertNotNil(MedicationStore(fileURL: url).day(for: .now)?.markedAt(.daytime))
    }

    func testPlausibilityWarnsOnLikelyTyposOnly() {
        XCTAssertNil(Plausibility.warning(for: entry(glucose: 5.5, carbs: 4, insulin: 8)))
        XCTAssertNil(Plausibility.warning(for: entry(glucose: 33.3)))
        XCTAssertNotNil(Plausibility.warning(for: entry(glucose: 55)))
        XCTAssertNotNil(Plausibility.warning(for: entry(glucose: 0.55)))
        XCTAssertNotNil(Plausibility.warning(for: entry(glucose: nil, carbs: 45)))
        XCTAssertNotNil(Plausibility.warning(for: entry(glucose: nil, insulin: 150)))
        XCTAssertNil(Plausibility.warning(for: entry(glucose: nil, carbs: 0)))
    }

    func testSelectedDayFollowsTodayAcrossMidnightOnly() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
        }
        let evening = try date(26, 22)
        let morning = try date(27, 8)
        // Was looking at "today" in the evening; reopened next morning.
        XCTAssertEqual(DiaryStats.followToday(selected: evening, previousToday: evening,
                                              now: morning, calendar: calendar), morning)
        // A past day chosen on purpose is kept.
        XCTAssertNil(DiaryStats.followToday(selected: try date(20, 12), previousToday: evening,
                                            now: morning, calendar: calendar))
        // Same day: nothing to do.
        XCTAssertNil(DiaryStats.followToday(selected: evening, previousToday: evening,
                                            now: try date(26, 23), calendar: calendar))
    }

    @MainActor
    func testBackupRoundTrip() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = DiaryStore(fileURL: folder.appendingPathComponent("a.json"))
        let records = [entry(glucose: 5.5, note: "a"), entry(glucose: nil, carbs: 3, date: .now.addingTimeInterval(-60))]
        for record in records { try source.save(record) }
        let backup = try source.backupData()

        let target = DiaryStore(fileURL: folder.appendingPathComponent("b.json"))
        try target.save(entry(glucose: 9))
        let aside = try XCTUnwrap(try target.restore(from: backup))
        XCTAssertEqual(target.entries, source.entries)
        XCTAssertEqual(DiaryStore(fileURL: folder.appendingPathComponent("b.json")).entries, source.entries)
        XCTAssertEqual(try DiaryStore.decode(Data(contentsOf: aside)).first?.glucose, 9)
    }

    @MainActor
    func testBackupVersion3CarriesPillsAndRestoresBoth() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourcePills = MedicationStore(fileURL: folder.appendingPathComponent("p1.json"))
        try sourcePills.setEnabled(true, slot: .evening)
        try sourcePills.rename(.evening, to: "Вечерние")
        try sourcePills.setTaken(true, slot: .evening, date: .now)
        let records = [entry(glucose: 7.4, note: "x")]
        let data = try DiaryBackup(entries: records, medication: sourcePills.archive).encoded()
        XCTAssertEqual(try JSONDecoder().decode([String: AnyDecodableVersion].self, from: data)["version"]?.value, 4)

        let backup = try DiaryBackup.decode(data)
        XCTAssertEqual(backup.entries, records)
        XCTAssertEqual(backup.medication, sourcePills.archive)
        XCTAssertEqual(backup.pillMarkCount, 1)

        let diary = DiaryStore(fileURL: folder.appendingPathComponent("d.json"))
        let pills = MedicationStore(fileURL: folder.appendingPathComponent("p2.json"))
        try pills.setTaken(true, slot: .daytime, date: .now)
        try diary.restore(from: backup.diaryData())
        XCTAssertNotNil(try pills.restore(try XCTUnwrap(backup.medication)))
        XCTAssertEqual(diary.entries, records)
        XCTAssertEqual(MedicationStore(fileURL: folder.appendingPathComponent("p2.json")).archive, sourcePills.archive)
        // The diary file inside the app keeps its own version-2 format.
        XCTAssertEqual(try DiaryStore.decode(Data(contentsOf: folder.appendingPathComponent("d.json"))), records)
    }

    func testEncryptedBackupRoundTripAndWrongPassword() throws {
        let plain = try DiaryBackup(entries: [entry(glucose: 6.2, note: "секрет")], medication: .empty).encoded()
        let sealed = try BackupCrypto.encrypt(plain, password: "correct horse", rounds: 1_000)
        XCTAssertTrue(BackupCrypto.isEncrypted(sealed))
        XCTAssertFalse(BackupCrypto.isEncrypted(plain))
        // Nothing readable inside the file.
        XCTAssertNil(sealed.range(of: Data("секрет".utf8)))
        XCTAssertNil(sealed.range(of: Data("glucose".utf8)))
        XCTAssertEqual(try BackupCrypto.decrypt(sealed, password: "correct horse"), plain)
        XCTAssertEqual(try DiaryBackup.decode(BackupCrypto.decrypt(sealed, password: "correct horse")).entries.first?.note, "секрет")
        XCTAssertThrowsError(try BackupCrypto.decrypt(sealed, password: "wrong")) {
            XCTAssertEqual($0 as? BackupCryptoError, .wrongPassword)
        }
        // Same password, different salt and nonce each time.
        XCTAssertNotEqual(try BackupCrypto.encrypt(plain, password: "correct horse", rounds: 1_000), sealed)
        // A changed byte (header or body) is rejected.
        for index in [8, sealed.count - 5] {
            var tampered = sealed
            tampered[index] ^= 0x01
            XCTAssertThrowsError(try BackupCrypto.decrypt(tampered, password: "correct horse"))
        }
        XCTAssertThrowsError(try BackupCrypto.decrypt(BackupCrypto.magic + Data([1, 2, 3]), password: "x"))
    }

    @MainActor
    func testDeleteAllRemovesEntriesMarksAndRestoreCopies() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let diary = DiaryStore(fileURL: folder.appendingPathComponent("diary-v1.json"))
        let pills = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        try diary.save(entry(glucose: 5))
        try pills.setEnabled(true, slot: .morning)
        try pills.rename(.morning, to: "Утренние")
        try pills.setTaken(true, slot: .morning, date: .now)
        try diary.restore(from: DiaryStore.encode([entry(glucose: 7)]))
        try pills.restore(pills.archive)
        let names = { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
        XCTAssertEqual(try names().filter { $0.contains("before-restore") }.count, 2)
        try diary.deleteAll()
        try pills.deleteAll()
        XCTAssertEqual(try names(), ["diary-v1.json", "medication-v1.json"])
        XCTAssertTrue(DiaryStore(fileURL: folder.appendingPathComponent("diary-v1.json")).entries.isEmpty)
        let reloaded = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        XCTAssertTrue(reloaded.days.isEmpty)
        XCTAssertEqual(reloaded.enabledSlots.first?.title, "Утренние") // settings stay
    }

    @MainActor
    func testWidgetSnapshotHoldsOnlyTodayAndHidesEverythingWhenLocked() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_796_040_000) // 2026-11-30 12:00 UTC
        let pills = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        try pills.setTaken(true, slot: .daytime, date: now, now: now, calendar: calendar)
        var grams = entry(glucose: nil, date: now.addingTimeInterval(-600))
        grams.carbGrams = 40
        let entries = [entry(glucose: 6, carbs: 2, date: now.addingTimeInterval(-3_600)),
                       entry(glucose: 9, date: now.addingTimeInterval(-7_200), note: "секрет"),
                       grams,
                       entry(glucose: 12, date: now.addingTimeInterval(-90_000))] // yesterday
        let open = WidgetSync.snapshot(entries: entries, medications: pills, locked: false,
                                       unit: .mmol, carbUnit: .breadUnits, low: 4, high: 10,
                                       inbox: WidgetPillInbox(), now: now, calendar: calendar)
        XCTAssertEqual(open.lastGlucose, 6)
        XCTAssertEqual(open.todayAverage, 7.5)
        XCTAssertEqual(open.todayReadings, 2)
        XCTAssertEqual(open.todayCarbs, 2)
        XCTAssertEqual(open.weekAverage ?? 0, 9, accuracy: 0.0001) // 6, 9, 12
        XCTAssertFalse(open.showWhenLocked)
        XCTAssertEqual(open.pills.map(\.slot), ["daytime", "bedtime"])
        XCTAssertNotNil(open.pills[0].takenAt)
        XCTAssertNil(open.pills[1].takenAt)
        XCTAssertNil(String(data: try open.encoded(), encoding: .utf8)?.range(of: "секрет"))
        let inGrams = WidgetSync.snapshot(entries: entries, medications: pills, locked: false,
                                          unit: .mgdl, carbUnit: .grams, low: 4, high: 10,
                                          inbox: WidgetPillInbox(), now: now, calendar: calendar)
        XCTAssertEqual(inGrams.todayCarbs, 40)
        XCTAssertTrue(inGrams.mgdl)
        // After midnight the widget shows a fresh day.
        let tomorrow = open.asOf(now.addingTimeInterval(86_400), calendar: calendar)
        XCTAssertNil(tomorrow.todayAverage)
        XCTAssertTrue(tomorrow.pills.allSatisfy { $0.takenAt == nil })
        XCTAssertEqual(tomorrow.lastGlucose, 6)
        // Locked: no values, no pill names.
        let locked = WidgetSync.snapshot(entries: entries, medications: pills, locked: true,
                                         unit: .mmol, carbUnit: .breadUnits, low: 4, high: 10,
                                         inbox: WidgetPillInbox(), now: now, calendar: calendar)
        XCTAssertTrue(locked.locked)
        XCTAssertNil(locked.lastGlucose)
        XCTAssertNil(locked.todayAverage)
        XCTAssertTrue(locked.pills.isEmpty)
    }

    @MainActor
    func testPillMarkedInWidgetIsSavedOnceByTheApp() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder); WidgetSync.clearInbox() }
        let pills = MedicationStore(fileURL: folder.appendingPathComponent("medication-v1.json"))
        let markedAt = Date.now.addingTimeInterval(-60)
        let today = WidgetShared.dayKey(for: markedAt)
        var inbox = WidgetPillInbox()
        inbox.add(slot: "bedtime", dayKey: today, at: markedAt)
        inbox.add(slot: "bedtime", dayKey: today, at: .now) // second tap: ignored
        inbox.add(slot: "unknown", dayKey: today, at: markedAt) // malformed: dropped
        XCTAssertEqual(inbox.marks.count, 2)
        try inbox.save()
        // Shown as taken even before the app has saved it.
        let pending = WidgetSync.snapshot(entries: [], medications: pills, locked: false, unit: .mmol,
                                          carbUnit: .breadUnits, low: 4, high: 10)
        XCTAssertNotNil(pending.pills.first { $0.slot == "bedtime" }?.takenAt)
        WidgetSync.takeInbox(into: pills)
        XCTAssertEqual(pills.day(for: markedAt)?.markedAt(.bedtime)?.timeIntervalSince1970 ?? 0,
                       markedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertTrue(WidgetPillInbox.load().marks.isEmpty)
        WidgetSync.takeInbox(into: pills) // nothing left: no change
        XCTAssertEqual(pills.days.count, 1)
    }

    func testUnusualValueWarningListsValuesCleanly() throws {
        var e = entry(glucose: 55, carbs: 40)
        e.insulin = 150
        let text = try XCTUnwrap(Plausibility.warning(for: e))
        XCTAssertFalse(text.contains("String(localized"))
        XCTAssertTrue(text.contains("55"), text)
        XCTAssertTrue(text.contains("40"), text)
        XCTAssertFalse(text.contains(".."), text)
    }

    func testRangeLimitsInMgdlMatchWhatTheUserSees() {
        let low = RangeSettings.defaultLow, high = RangeSettings.defaultHigh // shown as 70–180
        let typed70 = GlucoseUnit.mgdl.mmol(70), typed180 = GlucoseUnit.mgdl.mmol(180)
        XCTAssertFalse(RangeSettings.isBelow(typed70, low, unit: .mgdl))
        XCTAssertFalse(RangeSettings.isAbove(typed180, high, unit: .mgdl))
        XCTAssertTrue(RangeSettings.isBelow(GlucoseUnit.mgdl.mmol(69), low, unit: .mgdl))
        XCTAssertTrue(RangeSettings.isAbove(GlucoseUnit.mgdl.mmol(181), high, unit: .mgdl))
        // mmol/L keeps the exact 1.0 rule.
        XCTAssertTrue(RangeSettings.isBelow(3.8, low, unit: .mmol))
        XCTAssertTrue(RangeSettings.isInRange(3.9, low, high, unit: .mmol))
        XCTAssertTrue(RangeSettings.isAbove(10.1, high, unit: .mmol))
    }

    func testEditableNumbersAlwaysParseInAnyRegion() {
        for id in ["ar_EG", "fa_IR", "hi_IN_u_nu_deva", "ru_RU", "en_US", "de_DE"] {
            let text = NumberInput.editable(5.5, locale: Locale(identifier: id))
            XCTAssertEqual(NumberInput.parse(text), 5.5, id)
        }
        XCTAssertEqual(NumberInput.parse("٥٫٥"), 5.5) // typed on an Arabic keypad
        XCTAssertEqual(NumberInput.parse("۱۲"), 12)
    }

    func testGreetingFollowsTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int) -> String {
            Greeting.now(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: hour))!, calendar: calendar)
        }
        XCTAssertEqual(Set([at(5), at(11)]).count, 1)
        XCTAssertEqual(Set([at(12), at(16)]).count, 1)
        XCTAssertEqual(Set([at(17), at(22)]).count, 1)
        XCTAssertEqual(Set([at(23), at(0), at(4)]).count, 1)
        XCTAssertEqual(Set([at(8), at(13), at(19), at(2)]).count, 4)
    }

    func testOldBackupsStillRestoreWithoutPills() throws {
        let records = [entry(glucose: 5.1)]
        let backup = try DiaryBackup.decode(DiaryStore.encode(records))
        XCTAssertEqual(backup.entries, records)
        XCTAssertNil(backup.medication)
        XCTAssertThrowsError(try DiaryBackup.decode(Data(#"{"version":5,"entries":[]}"#.utf8))) {
            XCTAssertEqual($0 as? StorageError, .unsupportedVersion)
        }
    }

    @MainActor
    func testRestoreRecoversCorruptDiaryAndKeepsOriginalCopy() throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("diary.json")
        let corrupt = Data("invalid json".utf8)
        try corrupt.write(to: url)
        let store = DiaryStore(fileURL: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try store.backupData())

        // An invalid backup changes nothing.
        XCTAssertThrowsError(try store.restore(from: Data("{}".utf8)))
        XCTAssertNotNil(store.loadError)
        XCTAssertEqual(try Data(contentsOf: url), corrupt)

        let backup = try DiaryStore.encode([entry(glucose: 6.1)])
        let aside = try XCTUnwrap(try store.restore(from: backup))
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.entries.first?.glucose, 6.1)
        XCTAssertEqual(try Data(contentsOf: aside), corrupt)
    }
}

/// Reads only the integer "version" field of a JSON object.
private struct AnyDecodableVersion: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Int.self)
    }
}
