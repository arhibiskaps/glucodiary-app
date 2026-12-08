import Foundation

/// Data shared between the app and its widgets through the App Group.
///
/// Privacy: the app writes only what the widgets show (last reading, today's
/// average and carbs, today's pill marks), never the diary itself. With the
/// diary lock on, the snapshot holds no values at all.
enum WidgetShared {
    static let appGroup = "group.com.example.GlucoDiary"
    static let showWhenLockedKey = "widgetShowWhenLocked"
    static let newEntryURL = URL(string: "glucodiary://new")!
    static let diaryURL = URL(string: "glucodiary://diary")!

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }
    static var snapshotURL: URL? { folder?.appendingPathComponent("widget-snapshot.json") }
    static var inboxURL: URL? { folder?.appendingPathComponent("widget-pill-inbox.json") }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Readable by the widget after the first unlock since restart.
    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

struct WidgetSnapshot: Codable, Equatable {
    struct Pill: Codable, Equatable, Identifiable {
        var slot: String
        var title: String
        var takenAt: Date?
        var id: String { slot }
    }

    var locked: Bool
    var mgdl: Bool
    var grams: Bool
    var low: Double
    var high: Double
    var lastGlucose: Double?
    var lastGlucoseDate: Date?
    /// The day the "today" values below belong to.
    var dayKey: String
    var todayAverage: Double?
    var todayReadings: Int
    var todayCarbs: Double?
    /// Average of the last 7 days including today.
    var weekAverage: Double? = nil
    /// Off by default: values are hidden while the iPhone is locked.
    var showWhenLocked: Bool = false
    var pills: [Pill]

    static let empty = WidgetSnapshot(locked: false, mgdl: false, grams: false, low: 3.9, high: 10.0,
                                      lastGlucose: nil, lastGlucoseDate: nil, dayKey: "",
                                      todayAverage: nil, todayReadings: 0, todayCarbs: nil, pills: [])

    static func load() -> WidgetSnapshot? {
        guard let url = WidgetShared.snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }

    /// The snapshot as seen on `date`: after midnight the day values and pill
    /// marks belong to yesterday, so they are cleared.
    func asOf(_ date: Date, calendar: Calendar = .current) -> WidgetSnapshot {
        guard dayKey != WidgetShared.dayKey(for: date, calendar: calendar) else { return self }
        var copy = self
        copy.dayKey = WidgetShared.dayKey(for: date, calendar: calendar)
        copy.todayAverage = nil
        copy.todayReadings = 0
        copy.todayCarbs = nil
        copy.weekAverage = nil
        copy.pills = pills.map { Pill(slot: $0.slot, title: $0.title, takenAt: nil) }
        return copy
    }
}

/// Pill marks made from the widget, waiting for the app to take them into
/// the pill file. The widget never edits the app's own files.
struct WidgetPillInbox: Codable, Equatable {
    struct Mark: Codable, Equatable {
        var dayKey: String
        var slot: String
        var at: Date
    }
    var marks: [Mark] = []

    static func load() -> WidgetPillInbox {
        guard let url = WidgetShared.inboxURL, let data = try? Data(contentsOf: url) else { return WidgetPillInbox() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(WidgetPillInbox.self, from: data)) ?? WidgetPillInbox()
    }

    func save() throws {
        guard let url = WidgetShared.inboxURL else { return }
        if marks.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try WidgetShared.write(try encoder.encode(self), to: url)
    }

    /// Adds a mark once per day and slot.
    mutating func add(slot: String, dayKey: String, at date: Date) {
        guard !marks.contains(where: { $0.slot == slot && $0.dayKey == dayKey }) else { return }
        marks.append(Mark(dayKey: dayKey, slot: slot, at: date))
    }
}
