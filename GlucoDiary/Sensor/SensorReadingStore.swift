import Foundation
import Combine

/// Sensor readings, stored apart from the diary in
/// Application Support/GlucoDiary/sensor-readings-v1/YYYY-MM-DD.json
/// (one small file per local day, so a new reading rewrites only one day).
/// The diary file (diary-v1.json) and DiaryStore are never touched.
@MainActor
final class SensorReadingStore: ObservableObject {
    static let currentVersion = 1

    private struct DayFile: Codable {
        let version: Int
        var readings: [SensorReading]
    }

    /// The newest stored reading, for the main screen and the entry editor.
    @Published private(set) var latest: SensorReading?
    /// Bumped on every change so views can refresh.
    @Published private(set) var revision = 0
    @Published private(set) var lastError: String?

    private let folder: URL
    private let calendar: Calendar
    private var days: [String: [SensorReading]] = [:]
    /// Day keys that have a file, so a long range only opens existing files.
    private var knownDays: Set<String> = []
    private let dayFormatter: DateFormatter

    init(folder: URL? = nil, calendar: Calendar = .current) {
        self.folder = folder ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("sensor-readings-v1", isDirectory: true)
        self.calendar = calendar
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        dayFormatter = formatter
        let files = (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? []
        knownDays = Set(files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
        latest = loadLatest()
    }

    // MARK: Writing

    /// Adds readings, skipping ones already stored (same serial and sensor
    /// minute) and invalid ones. Returns the readings that were new.
    @discardableResult
    func add(_ readings: [SensorReading]) -> [SensorReading] {
        var changedDays = Set<String>()
        var added: [SensorReading] = []
        for reading in readings.sorted(by: { $0.date < $1.date }) {
            guard reading.mgdl.isFinite, reading.mgdl > 0,
                  reading.date.timeIntervalSince1970.isFinite,
                  !reading.serial.isEmpty else { continue }
            let key = dayKey(reading.date)
            // A sensor minute near midnight could be dated into either day.
            let neighbours = [key, dayKey(reading.date.addingTimeInterval(-86_400)),
                              dayKey(reading.date.addingTimeInterval(86_400))]
            if neighbours.contains(where: { day($0).contains { $0.id == reading.id } }) { continue }
            days[key, default: []].append(reading)
            changedDays.insert(key)
            added.append(reading)
        }
        guard !added.isEmpty else { return [] }
        for key in changedDays {
            days[key]?.sort { $0.date < $1.date }
            do {
                try write(key)
            } catch {
                // Keep memory and disk consistent: drop what could not be saved.
                let failed = Set(added.filter { dayKey($0.date) == key }.map(\.id))
                days[key]?.removeAll { failed.contains($0.id) }
                added.removeAll { failed.contains($0.id) }
                lastError = String(localized: "Не удалось сохранить показания сенсора: \(error.localizedDescription)")
            }
        }
        if let newest = added.max(by: { $0.date < $1.date }), newest.date > (latest?.date ?? .distantPast) {
            latest = newest
        }
        if !added.isEmpty { revision += 1 }
        return added
    }

    // MARK: Reading

    /// Readings with `start <= date < end`, oldest first.
    func readings(from start: Date, to end: Date) -> [SensorReading] {
        guard start < end else { return [] }
        // yyyy-MM-dd keys sort like dates; one day of margin for readings dated near midnight.
        let first = dayKey(max(start, .distantPast).addingTimeInterval(-86_400))
        let last = dayKey(min(end, .distantFuture).addingTimeInterval(86_400))
        return knownDays.union(days.keys)
            .filter { $0 >= first && $0 <= last }
            .sorted()
            .flatMap { day($0).filter { $0.date >= start && $0.date < end } }
            .sorted { $0.date < $1.date }
    }

    /// The reading closest to `date`, if one is within `tolerance`.
    func nearest(to date: Date, within tolerance: TimeInterval) -> SensorReading? {
        readings(from: date.addingTimeInterval(-tolerance), to: date.addingTimeInterval(tolerance + 1))
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    var hasAnyReadings: Bool { latest != nil }

    // MARK: Files

    private func dayKey(_ date: Date) -> String { dayFormatter.string(from: date) }

    private func url(_ key: String) -> URL { folder.appendingPathComponent("\(key).json") }

    private func day(_ key: String) -> [SensorReading] {
        if let cached = days[key] { return cached }
        let loaded = load(key)
        days[key] = loaded
        return loaded
    }

    private func load(_ key: String) -> [SensorReading] {
        let file = url(key)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do {
            let decoded = try JSONDecoder().decode(DayFile.self, from: Data(contentsOf: file))
            guard decoded.version <= Self.currentVersion else {
                lastError = String(localized: "Файл показаний сенсора \(key) создан более новой версией и не изменён.")
                return []
            }
            return decoded.readings
        } catch {
            lastError = String(localized: "Файл показаний сенсора \(key) не прочитан и не изменён: \(error.localizedDescription)")
            return []
        }
    }

    private func write(_ key: String) throws {
        let file = url(key)
        // Never overwrite a file that exists but could not be read.
        if FileManager.default.fileExists(atPath: file.path) {
            let existing = try JSONDecoder().decode(DayFile.self, from: Data(contentsOf: file))
            guard existing.version <= Self.currentVersion else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(DayFile(version: Self.currentVersion, readings: days[key] ?? []))
        try data.write(to: file, options: storageWriteOptions)
        knownDays.insert(key)
    }

    private func loadLatest() -> SensorReading? {
        for key in knownDays.sorted().reversed() {
            if let newest = day(key).max(by: { $0.date < $1.date }) { return newest }
        }
        return nil
    }
}

/// Derived values for display. Pure functions, unit tested.
enum SensorStats {
    /// Data older than this is shown as stale.
    static let staleAfter: TimeInterval = 15 * 60
    /// A longer pause between two readings is a gap: the graph line breaks there.
    /// Above 15 minutes, so 15-minute history values read over NFC join up.
    static let gapThreshold: TimeInterval = 20 * 60
    /// How far back a Libre 2 sensor keeps history (32 values, 15 minutes apart).
    static let sensorHistoryWindow: TimeInterval = 8 * 3600

    /// Gaps between consecutive readings of one sensor within the window, oldest first.
    static func gaps(_ readings: [SensorReading], serial: String, since start: Date) -> [DateInterval] {
        let dates = readings.filter { $0.serial == serial && $0.date >= start }.map(\.date).sorted()
        return zip(dates, dates.dropFirst()).compactMap { previous, next in
            next.timeIntervalSince(previous) > gapThreshold ? DateInterval(start: previous, end: next) : nil
        }
    }

    static func isStale(_ reading: SensorReading?, now: Date) -> Bool {
        guard let reading else { return true }
        return now.timeIntervalSince(reading.date) > staleAfter
    }

    enum Trend: Equatable {
        case risingQuickly, rising, stable, falling, fallingQuickly

        var arrow: String {
            switch self {
            case .risingQuickly: "↑"
            case .rising: "↗"
            case .stable: "→"
            case .falling: "↘"
            case .fallingQuickly: "↓"
            }
        }

        var title: String {
            switch self {
            case .risingQuickly: String(localized: "быстро растёт")
            case .rising: String(localized: "растёт")
            case .stable: String(localized: "стабильно")
            case .falling: String(localized: "снижается")
            case .fallingQuickly: String(localized: "быстро снижается")
            }
        }
    }

    /// Rate of change over the last 15 minutes (least squares), using the
    /// usual CGM thresholds of 1 and 2 mg/dL per minute. nil when there are
    /// too few recent values.
    static func trend(_ readings: [SensorReading], now: Date) -> Trend? {
        guard let newest = readings.max(by: { $0.date < $1.date }),
              !isStale(newest, now: now) else { return nil }
        let window = readings.filter {
            $0.serial == newest.serial && newest.date.timeIntervalSince($0.date) <= 15 * 60
                && $0.date <= newest.date
        }
        guard window.count >= 3,
              let first = window.min(by: { $0.date < $1.date }),
              newest.date.timeIntervalSince(first.date) >= 5 * 60 else { return nil }
        let xs = window.map { $0.date.timeIntervalSince(newest.date) / 60 }
        let ys = window.map(\.mgdl)
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = ys.reduce(0, +) / Double(ys.count)
        let denominator = xs.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard denominator > 0 else { return nil }
        let slope = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) } / denominator
        switch slope {
        case 2...: return .risingQuickly
        case 1..<2: return .rising
        case -1..<1: return .stable
        case -2 ..< -1: return .falling
        default: return .fallingQuickly
        }
    }

    /// Share of minutes in the last 24 hours (or since `since`, if later)
    /// for which a reading from `serial` was stored.
    static func receivedShare(_ readings: [SensorReading], serial: String, since: Date?, now: Date)
        -> (received: Int, expected: Int)? {
        let windowStart = max(now.addingTimeInterval(-86_400), since ?? .distantPast)
        let expected = Int(now.timeIntervalSince(windowStart) / 60)
        guard expected > 0 else { return nil }
        let minutes = Set(readings.filter { $0.serial == serial && $0.date >= windowStart && $0.date <= now }
            .map(\.sensorMinute))
        return (min(minutes.count, expected), expected)
    }

    /// "5,6", or "< 2,2" / "> 27,8" outside the range a Libre reader displays.
    static func display(_ reading: SensorReading) -> String {
        // 40 and 500 mg/dL, as Libre readers label them in mmol/L.
        if reading.mgdl < SensorUnits.displayRange.lowerBound { return "< 2,2" }
        if reading.mgdl > SensorUnits.displayRange.upperBound { return "> 27,8" }
        return NumberInput.display(roundedMmol(reading), digits: 1)
    }

    /// One decimal, as a meter shows it.
    static func roundedMmol(_ reading: SensorReading) -> Double {
        (reading.mmol * 10).rounded() / 10
    }
}
