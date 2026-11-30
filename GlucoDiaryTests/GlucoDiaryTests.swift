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
        XCTAssertEqual(NumberInput.parse(NumberInput.editable(0.000001)), 0.000001)
        XCTAssertEqual(NumberInput.display(0.025), "0,025")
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
        XCTAssertEqual(store.day(for: now)?.daytimeMarkedAt, now)
        XCTAssertNil(store.day(for: now)?.bedtimeMarkedAt)
        try store.setTaken(true, slot: .bedtime, date: now, now: now)
        try store.setTaken(true, slot: .bedtime, date: yesterday, now: now)
        let loaded = MedicationStore(fileURL: url)
        XCTAssertNil(loaded.loadError)
        XCTAssertEqual(loaded.days.count, 2)
        XCTAssertEqual(loaded.day(for: now)?.bedtimeMarkedAt, now)
        XCTAssertNil(loaded.day(for: yesterday)?.daytimeMarkedAt)
        XCTAssertEqual(loaded.day(for: yesterday)?.bedtimeMarkedAt, now)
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
        XCTAssertEqual(store.day(for: now)?.daytimeMarkedAt, now)
        try store.setTaken(true, slot: .bedtime, date: now, now: now)
        try store.setTaken(false, slot: .daytime, date: now, now: now)
        XCTAssertNil(MedicationStore(fileURL: url).day(for: now)?.daytimeMarkedAt)
        XCTAssertNotNil(MedicationStore(fileURL: url).day(for: now)?.bedtimeMarkedAt)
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
        XCTAssertTrue(text.contains("\"version\" : 2"))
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
        let original = Data(#"{"version": 3, "entries": [], "somethingNew": true}"#.utf8)
        try original.write(to: url)
        let store = DiaryStore(fileURL: url)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try DiaryStore.decode(original)) { error in
            XCTAssertEqual(error as? StorageError, .unsupportedVersion)
        }
        XCTAssertThrowsError(try store.save(entry()))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testCSVUsesDecimalCommaForRussianExcel() {
        let csv = CSVExport.make([entry(glucose: 5.5, carbs: 2.25, insulin: 10)])
        XCTAssertTrue(csv.contains("\"5,5\";\"2,25\";\"10\""))
        XCTAssertFalse(csv.contains("5.5"))
        XCTAssertTrue(csv.contains("Быстрый / короткий"))
        XCTAssertTrue(csv.contains("Без отметки"))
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

    // MARK: Insulin calculator

    func testCalculatorFormulaMatchesUserExamples() throws {
        // 4 ХЕ, no coefficient, no correction: base dose only.
        let base = InsulinCalculator.calculate(breadUnits: 4, coefficient: nil, correction: nil, roundingStep: nil)
        XCTAssertEqual(base.result, 4)
        XCTAssertEqual(base.formula, "4 ХЕ = 4 ед.")

        let withCoefficient = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: nil, roundingStep: nil)
        XCTAssertEqual(withCoefficient.result, 6)

        let full = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: 1, roundingStep: nil)
        XCTAssertEqual(full.result, 7)
        XCTAssertEqual(full.formula, "4 ХЕ × 1,5 + 1 = 7 ед.")

        let less = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: -1, roundingStep: nil)
        XCTAssertEqual(less.result, 5)
        XCTAssertEqual(less.formula, "4 ХЕ × 1,5 − 1 = 5 ед.")

        // Correction only, no food.
        XCTAssertEqual(InsulinCalculator.calculate(breadUnits: 0, coefficient: 1.5, correction: 2,
                                                   roundingStep: nil).result, 2)
        // Floating-point noise is not shown: 3 × 1,1 = 3,3, not 3,3000000000000003.
        XCTAssertEqual(InsulinCalculator.calculate(breadUnits: 3, coefficient: 1.1, correction: nil,
                                                   roundingStep: nil).result, 3.3)
    }

    func testCalculatorNeverGoesBelowZeroAndRoundsOnlyWhenAsked() {
        let clamped = InsulinCalculator.calculate(breadUnits: 1, coefficient: nil, correction: -3, roundingStep: nil)
        XCTAssertEqual(clamped.result, 0)
        XCTAssertTrue(clamped.isClampedToZero)
        XCTAssertEqual(clamped.formula, "1 ХЕ − 3 = −2 → 0 ед.")

        let unrounded = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.3, correction: nil, roundingStep: nil)
        XCTAssertEqual(unrounded.result, 5.2)
        XCTAssertFalse(unrounded.isClampedToZero)

        let wholeUnits = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.3, correction: nil, roundingStep: 1)
        XCTAssertEqual(wholeUnits.result, 5)
        XCTAssertEqual(wholeUnits.formula, "4 ХЕ × 1,3 = 5,2 → 5 ед.")
        XCTAssertEqual(InsulinCalculator.calculate(breadUnits: 3, coefficient: 1.25, correction: nil,
                                                   roundingStep: 0.5).result, 4)   // 3,75 → 4
        XCTAssertEqual(InsulinCalculator.calculate(breadUnits: 3, coefficient: 1.15, correction: nil,
                                                   roundingStep: 0.5).result, 3.5) // 3,45 → 3,5
    }

    func testCalculatorFieldParsing() throws {
        func run(_ xe: String, _ coefficient: String = "", _ correction: String = "",
                 negative: Bool = false) -> Result<InsulinCalculation, CalculatorError>? {
            InsulinCalculator.calculate(breadUnits: xe, coefficient: coefficient, correction: correction,
                                        correctionIsNegative: negative, roundingStep: nil)
        }
        // Hidden while ХЕ is empty or not a number.
        XCTAssertNil(run(""))
        XCTAssertNil(run("4,"))
        // Both optional fields may stay empty.
        XCTAssertEqual(try run("4")?.get().result, 4)
        XCTAssertEqual(try run("4", "1,5", "1")?.get().result, 7)
        XCTAssertEqual(try run("4", "1.5", "1", negative: true)?.get().result, 5)
        // "0" correction is the same as none.
        XCTAssertNil(try run("4", "", "0")?.get().correction)
        for bad in ["0", "abc", "-1", "15"] {
            guard case .failure = run("4", bad) else { return XCTFail("coefficient \(bad)") }
        }
        guard case .failure = run("4", "", "-1") else { return XCTFail("correction sign is a switch") }
    }

    func testOldEntriesHaveNoCalculationAndStayUnchangedOnDisk() throws {
        // An entry without a calculation is written exactly as before: no new key.
        let plain = entry(glucose: 6, carbs: 4, insulin: 4)
        let json = String(decoding: try DiaryStore.encode([plain]), as: UTF8.self)
        XCTAssertFalse(json.contains("calculation"))

        let version1 = """
        {"version":1,"entries":[{"id":"\(UUID().uuidString)","date":700000000,"glucose":5.5,"breadUnits":4,\
        "insulin":4,"insulinKind":"Быстрый / короткий","context":"До еды","note":""}]}
        """
        let loaded = try DiaryStore.decode(Data(version1.utf8))
        XCTAssertNil(loaded.first?.calculation)
        XCTAssertEqual(loaded.first?.insulin, 4)
    }

    @MainActor
    func testCalculationIsStoredAsRecordAndNotRecalculated() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("diary.json")
        let store = DiaryStore(fileURL: url)

        // Calculated 7, actually injected 6,5 (edited by hand after "Подставить").
        let calculation = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: 1, roundingStep: nil)
        var record = entry(glucose: 8, carbs: 4, insulin: 6.5)
        record.calculation = calculation
        try store.save(record)

        // A later change of the default coefficient must not touch it.
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: InsulinCalculator.Key.defaultCoefficient)
        defer { defaults.set(previous, forKey: InsulinCalculator.Key.defaultCoefficient) }
        defaults.set(2.0, forKey: InsulinCalculator.Key.defaultCoefficient)

        let reloaded = DiaryStore(fileURL: url)
        let saved = try XCTUnwrap(reloaded.entries.first)
        XCTAssertEqual(saved.insulin, 6.5)
        XCTAssertEqual(saved.calculation, calculation)
        XCTAssertEqual(saved.calculation?.coefficient, 1.5)
        XCTAssertEqual(saved.calculation?.result, 7)

        // A damaged calculation is rejected like any other invalid value.
        var broken = record
        broken.calculation?.coefficient = 0
        XCTAssertFalse(broken.isValid)
        XCTAssertThrowsError(try store.save(broken))
    }

    func testCSVIncludesCalculation() {
        var record = entry(glucose: 8, carbs: 4, insulin: 7)
        record.calculation = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: 1, roundingStep: nil)
        let csv = CSVExport.make([record, entry(glucose: 5)])
        XCTAssertTrue(csv.contains(";Расчёт инсулина"))
        XCTAssertTrue(csv.contains("\"4 ХЕ × 1,5 + 1 = 7 ед.\""))
    }

    // MARK: Glucose origin (sensor autofill)

    func testGlucoseOriginIsOptionalAndOnlyWrittenForSensorValues() throws {
        let manual = entry(glucose: 6.1)
        XCTAssertFalse(String(decoding: try DiaryStore.encode([manual]), as: UTF8.self).contains("glucoseOrigin"))

        var fromSensor = entry(glucose: 7.2)
        fromSensor.glucoseOrigin = .sensor
        let data = try DiaryStore.encode([fromSensor])
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"glucoseOrigin\" : \"sensor\""))
        XCTAssertEqual(try DiaryStore.decode(data).first?.glucoseOrigin, .sensor)

        let csv = CSVExport.make([manual, fromSensor, entry(glucose: nil, carbs: 2)])
        XCTAssertTrue(csv.contains(";Источник глюкозы"))
        XCTAssertTrue(csv.contains("\"вручную\""))
        XCTAssertTrue(csv.contains("\"сенсор\""))
    }

    // MARK: Localization

    func testEnglishTranslationIsComplete() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "Localizable", ofType: "strings",
                                                  inDirectory: nil, forLocalization: "en"))
        let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        XCTAssertGreaterThan(table.count, 300)
        XCTAssertEqual(table["Глюкоза"], "Glucose")
        XCTAssertEqual(table["ХЕ"], "BU")
        let cyrillic = table.filter { $0.value.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil }
        XCTAssertTrue(cyrillic.isEmpty, "Untranslated: \(cyrillic.keys.sorted().prefix(5))")
    }

    func testNumbersFollowTheRegionButCSVStaysFixed() {
        XCTAssertEqual(NumberInput.display(5.5, locale: Locale(identifier: "en_US")), "5.5")
        XCTAssertEqual(NumberInput.display(5.5, locale: Locale(identifier: "ru_RU")), "5,5")
        let calculation = InsulinCalculator.calculate(breadUnits: 4, coefficient: 1.5, correction: 1, roundingStep: nil)
        XCTAssertEqual(calculation.csvFormula, "4 ХЕ × 1,5 + 1 = 7 ед.")
        var entry = DiaryEntry(date: Date(timeIntervalSince1970: 0), glucose: 5.5, breadUnits: 4, insulin: 7,
                               insulinKind: .rapid, context: .beforeMeal, note: "")
        entry.calculation = calculation
        let csv = CSVExport.make([entry])
        XCTAssertTrue(csv.contains("\"5,5\""))
        XCTAssertTrue(csv.contains("\"Быстрый / короткий\""))
        XCTAssertTrue(csv.contains("\"До еды\""))
        XCTAssertTrue(csv.contains("ID;Дата UTC (ISO 8601);Глюкоза (ммоль/л)"))
    }
}
