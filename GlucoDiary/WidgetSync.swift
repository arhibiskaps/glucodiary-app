import Foundation
import WidgetKit

/// Keeps the widgets' small snapshot up to date and takes in the pill marks
/// made from the widget.
@MainActor
enum WidgetSync {
    static func snapshot(entries: [DiaryEntry], medications: MedicationStore, locked: Bool,
                         unit: GlucoseUnit, carbUnit: CarbUnit, low: Double, high: Double,
                         showWhenLocked: Bool = false,
                         inbox: WidgetPillInbox = .load(),
                         now: Date = .now, calendar: Calendar = .current) -> WidgetSnapshot {
        let dayKey = WidgetShared.dayKey(for: now, calendar: calendar)
        var snapshot = WidgetSnapshot.empty
        snapshot.dayKey = dayKey
        snapshot.mgdl = unit == .mgdl
        snapshot.grams = carbUnit == .grams
        snapshot.low = low
        snapshot.high = high
        // With the diary lock on, the widgets get no values and no pill names.
        guard !locked else {
            snapshot.locked = true
            return snapshot
        }
        let last = entries.filter { $0.glucose != nil && $0.date <= now }.max { $0.date < $1.date }
        snapshot.showWhenLocked = showWhenLocked
        snapshot.lastGlucose = last?.glucose
        snapshot.lastGlucoseDate = last?.date
        let today = entries.filter { calendar.isDate($0.date, inSameDayAs: now) }
        let readings = today.compactMap(\.glucose)
        snapshot.todayReadings = readings.count
        snapshot.todayAverage = readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        let week = entries.filter { $0.date >= weekStart && $0.date <= now }.compactMap(\.glucose)
        snapshot.weekAverage = week.isEmpty ? nil : week.reduce(0, +) / Double(week.count)
        let carbs = today.compactMap { $0[keyPath: carbUnit.keyPath] }
        snapshot.todayCarbs = carbs.isEmpty ? nil : carbs.reduce(0, +)
        if medications.loadError == nil {
            let day = medications.day(for: now, calendar: calendar)
            snapshot.pills = medications.enabledSlots.map { setting in
                let pending = inbox.marks.first { $0.slot == setting.slot.rawValue && $0.dayKey == dayKey }
                return WidgetSnapshot.Pill(slot: setting.slot.rawValue, title: setting.title,
                                           takenAt: day?.markedAt(setting.slot) ?? pending?.at)
            }
        }
        return snapshot
    }

    private static var lastPublished: WidgetSnapshot?

    /// Writes the snapshot and refreshes the widgets, only when it changed.
    static func publish(_ snapshot: WidgetSnapshot) {
        guard snapshot != lastPublished, let url = WidgetShared.snapshotURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try WidgetShared.write(try snapshot.encoded(), to: url)
            lastPublished = snapshot
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            // Widgets are optional; the diary itself is unaffected.
        }
    }

    /// Moves pill marks made from the widget into the pill file. Marks that
    /// cannot be saved now (pill file unreadable) stay for the next time.
    static func takeInbox(into medications: MedicationStore, now: Date = .now,
                          calendar: Calendar = .current) {
        let inbox = WidgetPillInbox.load()
        guard !inbox.marks.isEmpty else { return }
        var handled: [WidgetPillInbox.Mark] = []
        for mark in inbox.marks {
            guard let slot = MedicationSlot(rawValue: mark.slot),
                  mark.dayKey == WidgetShared.dayKey(for: mark.at, calendar: calendar),
                  mark.at <= now.addingTimeInterval(60) else {
                handled.append(mark) // Malformed: drop it.
                continue
            }
            do {
                try medications.setTaken(true, slot: slot, date: mark.at, now: mark.at, calendar: calendar)
                handled.append(mark)
            } catch StorageError.unavailable {
                continue
            } catch {
                handled.append(mark)
            }
        }
        // The widget may have added marks meanwhile: remove only handled ones.
        var current = WidgetPillInbox.load()
        current.marks.removeAll { handled.contains($0) }
        try? current.save()
    }

    static func clearInbox() {
        try? WidgetPillInbox().save()
    }
}
