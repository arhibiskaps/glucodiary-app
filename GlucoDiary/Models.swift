import Foundation

/// Persisted values are stable keys. Display text lives in `title`, so it can
/// be reworded without breaking existing diary files.
enum InsulinKind: String, CaseIterable, Identifiable {
    case rapid
    case basal
    case other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .rapid: "Быстрый / короткий"
        case .basal: "Базальный / длительный"
        case .other: "Другой"
        }
    }

    var shortTitle: String {
        switch self {
        case .rapid: "быстрый"
        case .basal: "базальный"
        case .other: "другой"
        }
    }

    /// Frozen: the exact strings written by versions up to 1.3. Never edit.
    fileprivate static let legacyValues: [String: InsulinKind] = [
        "Быстрый / короткий": .rapid,
        "Базальный / длительный": .basal,
        "Другой": .other
    ]
}

extension InsulinKind: Codable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(rawValue: raw) ?? Self.legacyValues[raw] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown insulin kind: \(raw)"))
        }
        self = value
    }
}

enum MealContext: String, CaseIterable, Identifiable {
    case unspecified
    case fasting
    case beforeMeal
    case afterMeal
    case bedtime
    var id: String { rawValue }

    var title: String {
        switch self {
        case .unspecified: "Без отметки"
        case .fasting: "Натощак"
        case .beforeMeal: "До еды"
        case .afterMeal: "После еды"
        case .bedtime: "Перед сном"
        }
    }

    /// Frozen: the exact strings written by versions up to 1.3. Never edit.
    fileprivate static let legacyValues: [String: MealContext] = [
        "Без отметки": .unspecified,
        "Натощак": .fasting,
        "До еды": .beforeMeal,
        "После еды": .afterMeal,
        "Перед сном": .bedtime
    ]
}

extension MealContext: Codable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(rawValue: raw) ?? Self.legacyValues[raw] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown meal context: \(raw)"))
        }
        self = value
    }
}

struct DiaryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var date: Date
    var glucose: Double?
    var breadUnits: Double?
    var insulin: Double?
    var insulinKind: InsulinKind
    var context: MealContext
    var note: String

    var isValid: Bool {
        let values = [glucose, breadUnits, insulin].compactMap { $0 }
        guard date.timeIntervalSince1970.isFinite,
              !values.isEmpty,
              values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= NumberInput.maximum }) else {
            return false
        }
        return glucose.map { $0 > 0 } ?? true
    }
}

enum NumberInput {
    // Technical bound against pathological input and arithmetic overflow,
    // not a medically acceptable range.
    static let maximum = 1_000_000.0
    /// No exponent, grouping separator, sign or mixed decimal separators.
    /// Both the Russian decimal comma and decimal point are accepted.
    static func parse(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]+([.,][0-9]{1,6})?$"#,
                          options: .regularExpression) != nil,
              let number = Double(value.replacingOccurrences(of: ",", with: ".")),
              number.isFinite else { return nil }
        return number
    }

    static func display(_ value: Double?, digits: Int = 6) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(Locale(identifier: "ru_RU"))
            .precision(.fractionLength(0...digits)))
    }

    static func editable(_ value: Double?) -> String {
        guard let value else { return "" }
        return value.formatted(.number.locale(Locale(identifier: "ru_RU"))
            .grouping(.never).precision(.fractionLength(0...6)))
    }
}

/// A typo check, not a medical judgement: values outside these bounds are
/// still allowed, but the editor asks for confirmation before saving.
enum Plausibility {
    /// Home meters typically read about 0,6–33,3 mmol/L.
    static let glucose = 1.0...35.0
    static let maxBreadUnits = 30.0
    static let maxInsulin = 100.0

    static func warning(for entry: DiaryEntry) -> String? {
        var unusual: [String] = []
        if let glucose = entry.glucose, !Self.glucose.contains(glucose) {
            unusual.append("глюкоза \(NumberInput.display(glucose)) ммоль/л")
        }
        if let breadUnits = entry.breadUnits, breadUnits > maxBreadUnits {
            unusual.append("\(NumberInput.display(breadUnits)) ХЕ")
        }
        if let insulin = entry.insulin, insulin > maxInsulin {
            unusual.append("инсулин \(NumberInput.display(insulin)) ед.")
        }
        guard !unusual.isEmpty else { return nil }
        return "Необычное значение: \(unusual.joined(separator: ", ")). Проверьте, нет ли опечатки (например, 55 вместо 5,5)."
    }
}

struct TimeBucket: Identifiable {
    let hour: Int
    let values: [Double]
    var id: Int { hour }
    var label: String { String(format: "%02d–%02d", hour, hour + 3) }
    var mean: Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
    var minimum: Double? { values.min() }
    var maximum: Double? { values.max() }
}

struct RangeCount: Identifiable {
    let id: Int
    let label: String
    let count: Int
    let total: Int
    var percent: Double { total == 0 ? 0 : Double(count) / Double(total) * 100 }
}

struct OutsideRangeBucket: Identifiable {
    let hour: Int
    let below: Int
    let above: Int
    var id: Int { hour }
    var label: String { String(format: "%02d–%02d", hour, hour + 3) }
}

enum ReminderPlan {
    static let interval: TimeInterval = 3 * 60 * 60
    static let identifier = "GlucoDiary.three-hour-reminder"

    /// Uses the same event timestamp as the diary timer. Past-due reminders
    /// are not replayed when opening the app or enabling notifications.
    static func nextDate(lastEntryDate: Date?, now: Date = .now) -> Date? {
        guard let lastEntryDate, lastEntryDate <= now else { return nil }
        let due = lastEntryDate.addingTimeInterval(interval)
        return due > now ? due : nil
    }
}

enum DiaryStats {
    /// One positive-XE entry represents one meal. Missing/zero XE is not a meal.
    static func meanBreadUnits(_ entries: [DiaryEntry]) -> Double? {
        let meals = entries.compactMap(\.breadUnits).filter { $0 > 0 }
        return meals.isEmpty ? nil : meals.reduce(0, +) / Double(meals.count)
    }

    /// A streak remains active through today if yesterday had a record.
    /// Multiple records in one day count once. Historical edits recalculate it.
    static func streak(_ entries: [DiaryEntry], now: Date = .now,
                       calendar: Calendar = .current) -> Int {
        let days = Set(entries.filter { $0.date <= now }
            .map { calendar.startOfDay(for: $0.date) })
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }
        var count = 0
        while days.contains(cursor) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }

    /// When the calendar day has changed since `previousToday` and the user
    /// was looking at that day, returns `now` so the view follows "today".
    /// A deliberately chosen past day is left alone (returns nil).
    static func followToday(selected: Date, previousToday: Date, now: Date,
                            calendar: Calendar = .current) -> Date? {
        guard !calendar.isDate(previousToday, inSameDayAs: now),
              calendar.isDate(selected, inSameDayAs: previousToday) else { return nil }
        return now
    }

    static func latestDate(_ entries: [DiaryEntry], now: Date = .now) -> Date? {
        entries.lazy.map(\.date).filter { $0 <= now }.max()
    }

    static func elapsed(since date: Date, now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(date)))
        let days = seconds / 86_400
        let clock = String(format: "%02d:%02d:%02d",
                           (seconds % 86_400) / 3_600, (seconds % 3_600) / 60, seconds % 60)
        return days > 0 ? "\(days) дн. \(clock)" : clock
    }

    static func outsideRange(_ entries: [DiaryEntry], low: Double, high: Double,
                             calendar: Calendar = .current) -> [OutsideRangeBucket] {
        buckets(entries, calendar: calendar).map {
            OutsideRangeBucket(hour: $0.hour,
                               below: $0.values.filter { $0 < low }.count,
                               above: $0.values.filter { $0 > high }.count)
        }
    }

    static func periodStart(ending date: Date, days: Int,
                            calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: -(max(1, days) - 1),
                      to: calendar.startOfDay(for: date))!
    }

    static func entries(_ entries: [DiaryEntry], ending date: Date,
                        days: Int, calendar: Calendar = .current) -> [DiaryEntry] {
        let start = periodStart(ending: date, days: days, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 1,
                                to: calendar.startOfDay(for: date))!
        return entries.filter { $0.date >= start && $0.date < end }
    }

    static func mean(_ entries: [DiaryEntry]) -> Double? {
        let values = entries.compactMap(\.glucose)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func coverage(_ entries: [DiaryEntry], calendar: Calendar = .current) -> Int {
        Set(entries.filter { $0.glucose != nil }
            .map { calendar.startOfDay(for: $0.date) }).count
    }

    static func buckets(_ entries: [DiaryEntry],
                        calendar: Calendar = .current) -> [TimeBucket] {
        stride(from: 0, to: 24, by: 3).map { hour in
            let values = entries.compactMap { entry -> Double? in
                let h = calendar.component(.hour, from: entry.date)
                return h >= hour && h < hour + 3 ? entry.glucose : nil
            }
            return TimeBucket(hour: hour, values: values)
        }
    }

    static func distribution(_ entries: [DiaryEntry], low: Double, high: Double) -> [RangeCount] {
        let values = entries.compactMap(\.glucose)
        return [
            RangeCount(id: 0, label: "Ниже \(NumberInput.display(low))",
                       count: values.filter { $0 < low }.count, total: values.count),
            RangeCount(id: 1, label: "\(NumberInput.display(low))–\(NumberInput.display(high))",
                       count: values.filter { $0 >= low && $0 <= high }.count, total: values.count),
            RangeCount(id: 2, label: "Выше \(NumberInput.display(high))",
                       count: values.filter { $0 > high }.count, total: values.count)
        ]
    }
}

/// Spreadsheet export, always in English (1.1): comma between columns,
/// decimal point in numbers, one row per diary entry and per pill mark.
enum CSVExport {
    static let header = ["Type", "ID", "Date UTC (ISO 8601)", "Local date", "Local time",
                         "Glucose (mmol/L)", "BU", "Insulin (units)", "Insulin type",
                         "Context", "Note", "Pill"]

    static func cell(_ text: String) -> String {
        // Prevent notes from being interpreted as spreadsheet formulas.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let guarded = ["=", "+", "-", "@"].contains(String(trimmed.prefix(1)))
            || text.hasPrefix("\t") || text.hasPrefix("\r")
            ? "'" + text : text
        return "\"" + guarded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Decimal point, no grouping, never an exponent: 7.4, 0.000001, 1000000.
    static func number(_ value: Double?) -> String {
        guard let value else { return "" }
        return value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...6)))
    }

    static func make(_ entries: [DiaryEntry], medication: MedicationArchive? = nil,
                     timeZone: TimeZone = .current) -> String {
        let utc = ISO8601DateFormatter()
        func local(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter
        }
        let day = local("yyyy-MM-dd"), time = local("HH:mm")

        var rows: [(date: Date, cells: [String])] = entries.map { entry in
            (entry.date, ["entry", entry.id.uuidString, utc.string(from: entry.date),
                          day.string(from: entry.date), time.string(from: entry.date),
                          number(entry.glucose), number(entry.breadUnits), number(entry.insulin),
                          entry.insulin == nil ? "" : entry.insulinKind.csvName,
                          entry.context.csvName, entry.note, ""])
        }
        if let medication {
            let names = Dictionary(uniqueKeysWithValues: medication.slots.map { ($0.slot, $0.title) })
            for record in medication.days {
                for slot in MedicationSlot.allCases {
                    guard let markedAt = record.markedAt(slot) else { continue }
                    // "Local date" is the day the mark is for, which can differ
                    // from the day it was made (marking yesterday's pill).
                    rows.append((markedAt, ["pill", "", utc.string(from: markedAt), record.dayKey,
                                            time.string(from: markedAt), "", "", "", "", "", "",
                                            names[slot] ?? slot.defaultTitle]))
                }
            }
        }
        let lines = [header.map(cell).joined(separator: ",")]
            + rows.sorted { $0.date < $1.date }.map { $0.cells.map(cell).joined(separator: ",") }
        // BOM so Excel reads Cyrillic notes and pill names as UTF-8.
        return "\u{FEFF}" + lines.joined(separator: "\r\n")
    }
}

extension InsulinKind {
    var csvName: String {
        switch self {
        case .rapid: "Rapid / short-acting"
        case .basal: "Basal / long-acting"
        case .other: "Other"
        }
    }
}

extension MealContext {
    var csvName: String {
        switch self {
        case .unspecified: ""
        case .fasting: "Fasting"
        case .beforeMeal: "Before meal"
        case .afterMeal: "After meal"
        case .bedtime: "Bedtime"
        }
    }
}
