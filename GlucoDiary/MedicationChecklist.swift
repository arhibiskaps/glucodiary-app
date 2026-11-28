import SwiftUI
import Foundation
import Combine

enum MedicationSlot: String, CaseIterable, Identifiable, Codable {
    case daytime
    case bedtime
    var id: String { rawValue }
    var title: String { self == .daytime ? "Днём" : "Перед сном" }
}

/// An explicit check-in, not a drug/dose prescription or a claim about
/// the actual ingestion time. The selected local calendar date is preserved.
struct MedicationDay: Identifiable, Codable, Equatable {
    let dayKey: String
    var daytimeMarkedAt: Date?
    var bedtimeMarkedAt: Date?
    var id: String { dayKey }

    func markedAt(_ slot: MedicationSlot) -> Date? {
        slot == .daytime ? daytimeMarkedAt : bedtimeMarkedAt
    }

    mutating func set(_ slot: MedicationSlot, markedAt: Date?) {
        switch slot {
        case .daytime: daytimeMarkedAt = markedAt
        case .bedtime: bedtimeMarkedAt = markedAt
        }
    }

    var isEmpty: Bool { daytimeMarkedAt == nil && bedtimeMarkedAt == nil }
    var isValid: Bool {
        guard dayKey.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#,
                           options: .regularExpression) != nil else { return false }
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] >= 1 else { return false }
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Self.key(for: date, calendar: calendar) == dayKey else { return false }
        return [daytimeMarkedAt, bedtimeMarkedAt].compactMap { $0 }
            .allSatisfy { $0.timeIntervalSince1970.isFinite }
    }

    static func key(for date: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d",
                      components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}

private struct MedicationArchive: Codable {
    let version: Int
    let days: [MedicationDay]
}

@MainActor
final class MedicationStore: ObservableObject {
    @Published private(set) var days: [MedicationDay] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("medication-v1.json")
        reload()
    }

    func day(for date: Date, calendar: Calendar = .current) -> MedicationDay? {
        let key = MedicationDay.key(for: date, calendar: calendar)
        return days.first { $0.dayKey == key }
    }

    func reload() {
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let archive = try JSONDecoder().decode(MedicationArchive.self,
                                                       from: Data(contentsOf: fileURL))
                guard archive.version == 1 else { throw StorageError.unsupportedVersion }
                guard archive.days.allSatisfy(\.isValid),
                      Set(archive.days.map(\.dayKey)).count == archive.days.count else {
                    throw StorageError.invalidEntry
                }
                days = archive.days.sorted { $0.dayKey > $1.dayKey }
            } else {
                days = []
            }
            loadError = nil
        } catch {
            loadError = "Не удалось прочитать отметки таблеток. \(error.localizedDescription)"
        }
    }

    func setTaken(_ taken: Bool, slot: MedicationSlot, date: Date,
                  now: Date = .now, calendar: Calendar = .current) throws {
        guard loadError == nil else { throw StorageError.unavailable }
        guard date.timeIntervalSince1970.isFinite, now.timeIntervalSince1970.isFinite,
              calendar.startOfDay(for: date) <= calendar.startOfDay(for: now) else {
            throw StorageError.invalidEntry
        }
        let key = MedicationDay.key(for: date, calendar: calendar)
        var record = day(for: date, calendar: calendar) ?? MedicationDay(dayKey: key)
        // Idempotent: a second "taken" call never creates another dose record.
        if taken {
            guard record.markedAt(slot) == nil else { return }
            record.set(slot, markedAt: now)
        } else {
            guard record.markedAt(slot) != nil else { return }
            record.set(slot, markedAt: nil)
        }
        guard record.isValid else { throw StorageError.invalidEntry }
        var updated = days.filter { $0.dayKey != key }
        if !record.isEmpty { updated.append(record) }
        updated.sort { $0.dayKey > $1.dayKey }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(MedicationArchive(version: 1, days: updated))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        days = updated
    }
}

@MainActor
struct MedicationChecklist: View {
    @EnvironmentObject private var medications: MedicationStore
    let date: Date
    @State private var clearing: MedicationSlot?
    @State private var error: String?

    var body: some View {
        Panel {
            Text("Таблетки").font(.headline)
            Text(date, format: .dateTime.day().month(.wide).year())
                .font(.caption).foregroundStyle(.secondary)
            if let loadError = medications.loadError {
                Text(loadError).font(.footnote).foregroundStyle(.secondary)
                Button("Повторить загрузку") { medications.reload() }
            } else {
                ForEach(MedicationSlot.allCases) { slot in
                    let markedAt = medications.day(for: date)?.markedAt(slot)
                    Button {
                        if markedAt != nil {
                            clearing = slot
                        } else {
                            setTaken(true, slot: slot)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: markedAt == nil ? "circle" : "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(markedAt == nil ? Color.secondary : Theme.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(slot.title).font(.body.weight(.medium))
                                if let markedAt {
                                    Text("Приём отмечен").font(.caption)
                                    Text("Время отметки: \(markedAt.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU"))))")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Не отмечено").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.primary)
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .background(Theme.blue.opacity(markedAt == nil ? 0.04 : 0.09),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("medication.\(slot.rawValue)")
                    .accessibilityLabel("Таблетки \(slot.title.lowercased()), \(markedAt == nil ? "не отмечено" : "приём отмечен")")
                    .accessibilityHint(markedAt == nil ? "Отметить уже выполненный приём" : "Снять отметку с подтверждением")
                }
                Text("Отмечайте уже выполненный приём по своему назначению. Пустая отметка не означает, что таблетки не приняты.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Снять отметку о приёме?",
            isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
            titleVisibility: .visible, presenting: clearing) { slot in
                Button("Снять отметку", role: .destructive) { setTaken(false, slot: slot) }
            } message: { slot in
                Text("Будет снята отметка «\(slot.title)» за выбранный день.")
            }
        .alert("Не удалось сохранить отметку",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func setTaken(_ taken: Bool, slot: MedicationSlot) {
        do {
            try medications.setTaken(taken, slot: slot, date: date)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
