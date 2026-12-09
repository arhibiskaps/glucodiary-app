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

    /// Russian name for the CSV export, whose format does not follow the app language.
    var csvTitle: String { Self.legacyValues.first { $0.value == self }?.key ?? rawValue }
    var shortTitle: String {
        switch self {
        case .rapid: String(localized: "быстрый")
        case .basal: String(localized: "базальный")
        case .other: String(localized: "другой")
        }
    }

    /// Frozen: the exact strings written by versions up to 1.3. Never edit.
    fileprivate static let legacyValues: [String: InsulinKind] = [
        "Быстрый / короткий": .rapid, // not localized: stored data
        "Базальный / длительный": .basal, // not localized: stored data
        "Другой": .other // not localized: stored data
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

    /// Russian name for the CSV export, whose format does not follow the app language.
    var csvTitle: String { Self.legacyValues.first { $0.value == self }?.key ?? rawValue }

    /// Frozen: the exact strings written by versions up to 1.3. Never edit.
    fileprivate static let legacyValues: [String: MealContext] = [
        "Без отметки": .unspecified, // not localized: stored data
        "Натощак": .fasting, // not localized: stored data
        "До еды": .beforeMeal, // not localized: stored data
        "После еды": .afterMeal, // not localized: stored data
        "Перед сном": .bedtime // not localized: stored data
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
    /// How the insulin dose was calculated, if the calculator was used.
    /// Optional and omitted from the file when nil, so entries written
    /// without it (all entries up to 1.3) stay byte-for-byte compatible.
    var calculation: InsulinCalculation? = nil
    /// Where "Глюкоза" came from. nil means typed by hand (all entries up to
    /// 1.3); only `.sensor` is ever written, so manual entries keep the old format.
    var glucoseOrigin: GlucoseOrigin? = nil

    var isValid: Bool {
        let values = [glucose, breadUnits, insulin].compactMap { $0 }
        guard date.timeIntervalSince1970.isFinite,
              !values.isEmpty,
              values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= NumberInput.maximum }),
              calculation?.isValid ?? true else {
            return false
        }
        return glucose.map { $0 > 0 } ?? true
    }
}

enum GlucoseOrigin: String, Codable, Equatable {
    /// Taken from the sensor value by autofill and not changed by the user.
    case sensor
}

/// What the calculator showed when "Подставить" was pressed: the user's own
/// inputs and the result. A record, never re-evaluated: changing the default
/// coefficient or rounding later does not touch saved entries.
///
/// dose = ХЕ × coefficient ± correction. The coefficient and the correction
/// are always typed by the user; nothing here is derived from glucose values.
struct InsulinCalculation: Codable, Equatable {
    var breadUnits: Double
    /// nil: not used (same as × 1).
    var coefficient: Double?
    /// Units to add (positive) or take away (negative); nil: none.
    var correction: Double?
    /// Pen step the result was rounded to; nil: not rounded.
    var roundingStep: Double?
    var result: Double

    /// Before clamping at zero and rounding.
    var exact: Double {
        InsulinCalculator.hundredths(breadUnits * (coefficient ?? 1) + (correction ?? 0))
    }

    /// The correction took more away than the base dose.
    var isClampedToZero: Bool { exact < 0 }

    var isValid: Bool {
        let limit = NumberInput.maximum
        guard [breadUnits, result].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= limit }) else { return false }
        if let coefficient, !(coefficient.isFinite && coefficient > 0 && coefficient <= limit) { return false }
        if let correction, !(correction.isFinite && abs(correction) <= limit) { return false }
        if let roundingStep, !(roundingStep.isFinite && roundingStep > 0 && roundingStep <= limit) { return false }
        return true
    }

    /// e.g. "4 ХЕ × 1,5 + 1 = 7 ед." or "4 ХЕ × 1,3 = 5,2 → 5 ед." in the app language.
    var formula: String {
        formula(breadUnitName: String(localized: "ХЕ"), insulinUnit: String(localized: "ед."), locale: .autoupdatingCurrent)
    }

    /// Always Russian with a decimal comma: the CSV export format is fixed.
    var csvFormula: String {
        formula(breadUnitName: "ХЕ", insulinUnit: "ед.", locale: NumberInput.csvLocale) // not localized: fixed export format
    }

    private func formula(breadUnitName: String, insulinUnit: String, locale: Locale) -> String {
        func number(_ value: Double) -> String { NumberInput.display(value, locale: locale) }
        var text = "\(number(breadUnits)) \(breadUnitName)"
        if let coefficient { text += " × \(number(coefficient))" }
        if let correction, correction != 0 {
            text += (correction > 0 ? " + " : " − ") + number(abs(correction))
        }
        text += " = " + (exact < 0 ? "−" : "") + number(abs(exact))
        if result != exact { text += " → \(number(result))" }
        return text + " " + insulinUnit
    }
}

enum InsulinCalculator {
    /// Technical bound against typos (e.g. 15 instead of 1,5), not a medical limit.
    static let maxCoefficient = 10.0
    static let roundingSteps = [0.5, 1.0]

    enum Key {
        static let enabled = "insulinCalculatorEnabled"
        /// 0 means "no default coefficient".
        static let defaultCoefficient = "insulinCoefficient"
        /// 0 means "do not round".
        static let roundingStep = "insulinRoundingStep"
    }

    static func hundredths(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    static func calculate(breadUnits: Double, coefficient: Double?, correction: Double?,
                          roundingStep: Double?) -> InsulinCalculation {
        let correction = correction == 0 ? nil : correction
        var calculation = InsulinCalculation(breadUnits: breadUnits, coefficient: coefficient,
                                             correction: correction, roundingStep: roundingStep,
                                             result: 0)
        var result = max(0, calculation.exact)
        if let roundingStep {
            result = hundredths((result / roundingStep).rounded(.toNearestOrAwayFromZero) * roundingStep)
        }
        calculation.result = result
        return calculation
    }

    /// Parses the editor fields. nil while ХЕ is empty or not a number
    /// (the calculator is hidden then); otherwise a result or an error text.
    static func calculate(breadUnits: String, coefficient: String, correction: String,
                          correctionIsNegative: Bool,
                          roundingStep: Double?) -> Result<InsulinCalculation, CalculatorError>? {
        guard let base = NumberInput.parse(breadUnits), base <= NumberInput.maximum else { return nil }
        var factor: Double?
        if !coefficient.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let value = NumberInput.parse(coefficient), value > 0 else {
                return .failure(CalculatorError(String(localized: "Коэффициент: введите число больше нуля, например 1,5, или оставьте поле пустым.")))
            }
            guard value <= maxCoefficient else {
                return .failure(CalculatorError(String(localized: "Коэффициент больше \(NumberInput.display(maxCoefficient)). Проверьте, нет ли опечатки (например, 15 вместо 1,5).")))
            }
            factor = value
        }
        var signed: Double?
        if !correction.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let value = NumberInput.parse(correction), value <= NumberInput.maximum else {
                return .failure(CalculatorError(String(localized: "Коррекция: введите число единиц, например 1 или 0,5, или оставьте поле пустым.")))
            }
            signed = correctionIsNegative ? -value : value
        }
        return .success(calculate(breadUnits: base, coefficient: factor, correction: signed,
                                  roundingStep: roundingStep))
    }
}

struct CalculatorError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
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

    /// The CSV export keeps the Russian decimal comma whatever the app language.
    static let csvLocale = Locale(identifier: "ru_RU")

    /// Numbers follow the device's region settings (5,5 or 5.5); input accepts both.
    static func display(_ value: Double?, digits: Int = 6, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(locale)
            .precision(.fractionLength(0...digits)))
    }

    static func editable(_ value: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value else { return "" }
        return value.formatted(.number.locale(locale)
            .grouping(.never).precision(.fractionLength(0...6)))
    }

    /// Example value for an empty field, e.g. "5,5" or "5.5".
    static func placeholder(_ value: Double, fractionDigits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)))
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
            unusual.append(String(localized: "глюкоза \(NumberInput.display(glucose)) ммоль/л"))
        }
        if let breadUnits = entry.breadUnits, breadUnits > maxBreadUnits {
            unusual.append(String(localized: "\(NumberInput.display(breadUnits)) ХЕ"))
        }
        if let insulin = entry.insulin, insulin > maxInsulin {
            unusual.append(String(localized: "инсулин \(NumberInput.display(insulin)) ед."))
        }
        guard !unusual.isEmpty else { return nil }
        return String(localized: "Необычное значение: \(unusual.joined(separator: ", ")). Проверьте, нет ли опечатки (например, 55 вместо 5,5).")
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
        return days > 0 ? String(localized: "\(days) дн. \(clock)") : clock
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
            RangeCount(id: 0, label: String(localized: "Ниже \(NumberInput.display(low))"),
                       count: values.filter { $0 < low }.count, total: values.count),
            RangeCount(id: 1, label: "\(NumberInput.display(low))–\(NumberInput.display(high))",
                       count: values.filter { $0 >= low && $0 <= high }.count, total: values.count),
            RangeCount(id: 2, label: String(localized: "Выше \(NumberInput.display(high))"),
                       count: values.filter { $0 > high }.count, total: values.count)
        ]
    }
}

enum CSVExport {
    static func cell(_ text: String) -> String {
        // Prevent notes from being interpreted as spreadsheet formulas.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let guarded = ["=", "+", "-", "@"].contains(String(trimmed.prefix(1)))
            || text.hasPrefix("\t") || text.hasPrefix("\r")
            ? "'" + text : text
        return "\"" + guarded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func make(_ entries: [DiaryEntry]) -> String {
        let formatter = ISO8601DateFormatter()
        // not localized: the CSV format (Russian headers, ";" and decimal comma) is fixed.
        var rows = ["ID;Дата UTC (ISO 8601);Глюкоза (ммоль/л);ХЕ;Инсулин (ед.);Тип инсулина;Контекст;Заметка;Расчёт инсулина;Источник глюкозы"] // not localized: fixed export format
        rows += entries.sorted { $0.date < $1.date }.map { entry in
            [
                entry.id.uuidString, formatter.string(from: entry.date),
                // Decimal comma, as Russian Excel expects with ";" separators;
                // "5.5" would be auto-converted to a date (5 May).
                NumberInput.editable(entry.glucose, locale: NumberInput.csvLocale),
                NumberInput.editable(entry.breadUnits, locale: NumberInput.csvLocale),
                NumberInput.editable(entry.insulin, locale: NumberInput.csvLocale),
                entry.insulin == nil ? "" : entry.insulinKind.csvTitle,
                entry.context.csvTitle, entry.note,
                entry.calculation?.csvFormula ?? "",
                entry.glucose == nil ? "" : entry.glucoseOrigin == .sensor ? "сенсор" : "вручную" // not localized: fixed export format
            ].map(cell).joined(separator: ";")
        }
        return "\u{FEFF}" + rows.joined(separator: "\r\n")
    }
}
