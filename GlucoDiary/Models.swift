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
        case .rapid: String(localized: "Быстрый / короткий")
        case .basal: String(localized: "Базальный / длительный")
        case .other: String(localized: "Другой")
        }
    }

    var shortTitle: String {
        switch self {
        case .rapid: String(localized: "быстрый")
        case .basal: String(localized: "базальный")
        case .other: String(localized: "другой")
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
        case .unspecified: String(localized: "Без отметки")
        case .fasting: String(localized: "Натощак")
        case .beforeMeal: String(localized: "До еды")
        case .afterMeal: String(localized: "После еды")
        case .bedtime: String(localized: "Перед сном")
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

/// How glucose is shown and typed. The diary always stores mmol/L; mg/dL is
/// converted for display and input only, so switching never changes records.
enum GlucoseUnit: String, CaseIterable, Identifiable {
    case mmol
    case mgdl
    var id: String { rawValue }

    static let key = "glucoseUnit"
    /// mg/dL per mmol/L (glucose molar mass 180.16 g/mol).
    static let factor = 18.016

    static var current: GlucoseUnit {
        GlucoseUnit(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .mmol
    }

    var label: String { self == .mmol ? String(localized: "ммоль/л") : String(localized: "мг/дл") }
    var title: String { self == .mmol ? String(localized: "ммоль/л") : String(localized: "мг/дл (США)") }

    func value(_ mmol: Double) -> Double { self == .mmol ? mmol : mmol * Self.factor }
    func mmol(_ value: Double) -> Double { self == .mmol ? value : value / Self.factor }

    /// mg/dL is always a whole number; mmol/L keeps up to `digits` decimals.
    func display(_ mmol: Double?, digits: Int = 6) -> String {
        guard let mmol else { return "—" }
        return self == .mmol ? NumberInput.display(mmol, digits: digits)
            : NumberInput.display(value(mmol).rounded(), digits: 0)
    }

    func editable(_ mmol: Double?) -> String {
        guard let mmol else { return "" }
        return self == .mmol ? NumberInput.editable(mmol) : NumberInput.editable(value(mmol).rounded())
    }

    var placeholder: String { self == .mmol ? NumberInput.editable(5.5) : "100" }
}

/// How carbohydrates are typed. Each entry keeps the unit it was typed in
/// (`breadUnits` or `carbGrams`); the app never converts between them.
enum CarbUnit: String, CaseIterable, Identifiable {
    case breadUnits
    case grams
    var id: String { rawValue }

    static let key = "carbUnit"
    static var current: CarbUnit {
        CarbUnit(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .breadUnits
    }

    var label: String { self == .breadUnits ? String(localized: "ХЕ") : String(localized: "г") }
    var title: String { self == .breadUnits ? String(localized: "ХЕ (хлебные единицы)") : String(localized: "Граммы углеводов") }
    var keyPath: KeyPath<DiaryEntry, Double?> { self == .breadUnits ? \.breadUnits : \.carbGrams }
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
    /// Carbohydrates in grams, as typed (since 1.1). Never derived from XE.
    var carbGrams: Double? = nil

    var isValid: Bool {
        let values = [glucose, breadUnits, insulin, carbGrams].compactMap { $0 }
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
        // Digits from any script (e.g. Arabic ٥٫٥) are read as 0–9.
        let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).map { c -> Character in
            if c == "٫" { return "." }
            if c.isNumber, let digit = c.wholeNumberValue, (0...9).contains(digit) { return Character(String(digit)) }
            return c
        })
        guard value.range(of: #"^[0-9]+([.,][0-9]{1,6})?$"#,
                          options: .regularExpression) != nil,
              let number = Double(value.replacingOccurrences(of: ",", with: ".")),
              number.isFinite else { return nil }
        return number
    }

    /// Numbers follow the iPhone's region: 5,5 or 5.5.
    static func display(_ value: Double?, digits: Int = 6, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(locale)
            .precision(.fractionLength(0...digits)))
    }

    /// Text put into an input field: digits 0–9 and the region's decimal
    /// separator (comma or point), so it always parses back.
    static func editable(_ value: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value else { return "" }
        let plain = value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...6)))
        return locale.decimalSeparator == "," ? plain.replacingOccurrences(of: ".", with: ",") : plain
    }
}

/// A typo check, not a medical judgement: values outside these bounds are
/// still allowed, but the editor asks for confirmation before saving.
enum Plausibility {
    /// Home meters typically read about 0,6–33,3 mmol/L.
    static let glucose = 1.0...35.0
    static let maxBreadUnits = 30.0
    static let maxCarbGrams = 300.0
    static let maxInsulin = 100.0

    static func warning(for entry: DiaryEntry) -> String? {
        var unusual: [String] = []
        if let glucose = entry.glucose, !Self.glucose.contains(glucose) {
            let unit = GlucoseUnit.current
            unusual.append(String(localized: "глюкоза \(unit.display(glucose)) \(unit.label)"))
        }
        if let breadUnits = entry.breadUnits, breadUnits > maxBreadUnits {
            unusual.append(String(localized: "\(NumberInput.display(breadUnits)) ХЕ"))
        }
        if let grams = entry.carbGrams, grams > maxCarbGrams {
            unusual.append(String(localized: "\(NumberInput.display(grams)) г углеводов"))
        }
        if let insulin = entry.insulin, insulin > maxInsulin {
            unusual.append(String(localized: "инсулин \(NumberInput.display(insulin)) ед."))
        }
        guard !unusual.isEmpty else { return nil }
        let example = GlucoseUnit.current == .mmol ? String(localized: "55 вместо 5,5") : String(localized: "1000 вместо 100")
        let values = unusual.joined(separator: ", ")
        return String(localized: "Необычное значение (\(values)). Проверьте, нет ли опечатки, например \(example).")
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
        meanCarbs(entries, unit: .breadUnits)
    }

    /// Mean per meal in one unit; entries typed in the other unit are not counted.
    static func meanCarbs(_ entries: [DiaryEntry], unit: CarbUnit) -> Double? {
        let meals = entries.compactMap { $0[keyPath: unit.keyPath] }.filter { $0 > 0 }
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
        return days > 0 ? String(localized: "\(days) дн. \(clock)") : clock
    }

    static func outsideRange(_ entries: [DiaryEntry], low: Double, high: Double,
                             calendar: Calendar = .current) -> [OutsideRangeBucket] {
        buckets(entries, calendar: calendar).map {
            OutsideRangeBucket(hour: $0.hour,
                               below: $0.values.filter { RangeSettings.isBelow($0, low) }.count,
                               above: $0.values.filter { RangeSettings.isAbove($0, high) }.count)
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
            RangeCount(id: 0, label: String(localized: "Ниже \(GlucoseUnit.current.display(low, digits: 1))"),
                       count: values.filter { RangeSettings.isBelow($0, low) }.count, total: values.count),
            RangeCount(id: 1, label: "\(GlucoseUnit.current.display(low, digits: 1))–\(GlucoseUnit.current.display(high, digits: 1))",
                       count: values.filter { RangeSettings.isInRange($0, low, high) }.count, total: values.count),
            RangeCount(id: 2, label: String(localized: "Выше \(GlucoseUnit.current.display(high, digits: 1))"),
                       count: values.filter { RangeSettings.isAbove($0, high) }.count, total: values.count)
        ]
    }
}

/// Spreadsheet export, always in English (1.1): comma between columns,
/// decimal point in numbers, one row per diary entry and per pill mark.
enum CSVExport {
    static let header = ["Type", "ID", "Date UTC (ISO 8601)", "Local date", "Local time",
                         "Glucose (mmol/L)", "Glucose (mg/dL)", "BU", "Carbs (g)",
                         "Insulin (units)", "Insulin type", "Context", "Note", "Pill"]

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
                          number(entry.glucose),
                          number(entry.glucose.map { GlucoseUnit.mgdl.value($0).rounded() }),
                          number(entry.breadUnits), number(entry.carbGrams), number(entry.insulin),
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
                                            time.string(from: markedAt), "", "", "", "", "", "", "", "",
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
