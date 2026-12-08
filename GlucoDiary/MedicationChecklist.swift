import SwiftUI
import Foundation
import Combine

/// Up to four check-in slots per day. The raw values are stable storage
/// keys (`daytime` and `bedtime` are the two fixed slots of 1.0).
enum MedicationSlot: String, CaseIterable, Identifiable, Codable, CodingKeyRepresentable {
    case morning
    case daytime
    case evening
    case bedtime
    var id: String { rawValue }

    var defaultTitle: String {
        switch self {
        case .morning: String(localized: "Утром")
        case .daytime: String(localized: "Днём")
        case .evening: String(localized: "Вечером")
        case .bedtime: String(localized: "Перед сном")
        }
    }
}

/// The user's choice for one slot: shown or hidden, and an optional own name.
/// Hiding a slot keeps its past marks (they stay in backups and CSV).
struct MedicationSlotSetting: Codable, Equatable, Identifiable {
    static let maxNameLength = 30

    let slot: MedicationSlot
    var enabled: Bool
    var name: String?
    var id: MedicationSlot { slot }

    var title: String {
        let custom = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? slot.defaultTitle : custom
    }

    var isValid: Bool { (name?.count ?? 0) <= Self.maxNameLength }

    /// 1.0 had two fixed slots, «Днём» and «Перед сном». They stay on by default.
    static let defaults: [MedicationSlotSetting] = MedicationSlot.allCases.map {
        MedicationSlotSetting(slot: $0, enabled: $0 == .daytime || $0 == .bedtime)
    }

    /// Always all four slots, in the fixed order, with at least one shown.
    static func isValidSet(_ settings: [MedicationSlotSetting]) -> Bool {
        settings.map(\.slot) == MedicationSlot.allCases
            && settings.allSatisfy(\.isValid)
            && settings.contains(where: \.enabled)
    }
}

/// An explicit check-in, not a drug/dose prescription or a claim about
/// the actual ingestion time. The selected local calendar date is preserved.
struct MedicationDay: Identifiable, Codable, Equatable {
    let dayKey: String
    var marks: [MedicationSlot: Date] = [:]
    var id: String { dayKey }

    func markedAt(_ slot: MedicationSlot) -> Date? { marks[slot] }

    mutating func set(_ slot: MedicationSlot, markedAt: Date?) {
        marks[slot] = markedAt
    }

    var isEmpty: Bool { marks.isEmpty }
    var isValid: Bool {
        guard dayKey.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#,
                           options: .regularExpression) != nil else { return false }
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] >= 1 else { return false }
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Self.key(for: date, calendar: calendar) == dayKey else { return false }
        return marks.values.allSatisfy { $0.timeIntervalSince1970.isFinite }
    }

    static func key(for date: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d",
                      components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}

/// Pill slots and marks together: the medication file, and the pill part of
/// a backup.
struct MedicationArchive: Codable, Equatable {
    /// 1: two fixed slots, `daytimeMarkedAt` / `bedtimeMarkedAt` (1.0).
    /// 2: four slots with settings, marks keyed by slot. Both are read; 2 is written.
    static let currentVersion = 2

    var version = currentVersion
    var slots: [MedicationSlotSetting]
    var days: [MedicationDay]

    static let empty = MedicationArchive(slots: MedicationSlotSetting.defaults, days: [])

    private struct Version: Decodable { let version: Int }
    private struct LegacyDay: Decodable {
        let dayKey: String
        let daytimeMarkedAt: Date?
        let bedtimeMarkedAt: Date?
    }
    private struct LegacyArchive: Decodable { let days: [LegacyDay] }

    /// Reads version 1 or 2 and validates it. Version 1 becomes version 2
    /// in memory; the file itself changes only on the next save.
    static func decode(_ data: Data) throws -> MedicationArchive {
        let decoder = JSONDecoder()
        let archive: MedicationArchive
        switch try decoder.decode(Version.self, from: data).version {
        case 1:
            let legacy = try decoder.decode(LegacyArchive.self, from: data)
            archive = MedicationArchive(slots: MedicationSlotSetting.defaults, days: legacy.days.map {
                var day = MedicationDay(dayKey: $0.dayKey)
                day.set(.daytime, markedAt: $0.daytimeMarkedAt)
                day.set(.bedtime, markedAt: $0.bedtimeMarkedAt)
                return day
            }.filter { !$0.isEmpty })
        case 2:
            archive = try decoder.decode(MedicationArchive.self, from: data)
        default:
            throw StorageError.unsupportedVersion
        }
        try archive.validate()
        return MedicationArchive(slots: archive.slots,
                                 days: archive.days.sorted { $0.dayKey > $1.dayKey })
    }

    func validate() throws {
        guard MedicationSlotSetting.isValidSet(slots),
              days.allSatisfy(\.isValid),
              Set(days.map(\.dayKey)).count == days.count else {
            throw StorageError.invalidEntry
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(MedicationArchive(slots: slots, days: days))
    }
}

@MainActor
final class MedicationStore: ObservableObject {
    @Published private(set) var days: [MedicationDay] = []
    @Published private(set) var slots: [MedicationSlotSetting] = MedicationSlotSetting.defaults
    @Published private(set) var loadError: String?
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("medication-v1.json")
        reload()
    }

    var enabledSlots: [MedicationSlotSetting] { slots.filter(\.enabled) }
    var archive: MedicationArchive { MedicationArchive(slots: slots, days: days) }

    func day(for date: Date, calendar: Calendar = .current) -> MedicationDay? {
        let key = MedicationDay.key(for: date, calendar: calendar)
        return days.first { $0.dayKey == key }
    }

    func reload() {
        do {
            let archive = FileManager.default.fileExists(atPath: fileURL.path)
                ? try MedicationArchive.decode(Data(contentsOf: fileURL)) : .empty
            days = archive.days
            slots = archive.slots
            loadError = nil
        } catch {
            loadError = String(localized: "Не удалось прочитать отметки таблеток. \(error.localizedDescription)")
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
        try write(MedicationArchive(slots: slots, days: updated))
    }

    /// Shows or hides a slot. The last shown slot cannot be hidden.
    func setEnabled(_ enabled: Bool, slot: MedicationSlot) throws {
        var updated = slots
        guard let index = updated.firstIndex(where: { $0.slot == slot }) else { return }
        updated[index].enabled = enabled
        try updateSlots(updated)
    }

    /// An empty name goes back to the default name.
    func rename(_ slot: MedicationSlot, to name: String) throws {
        var updated = slots
        guard let index = updated.firstIndex(where: { $0.slot == slot }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The default name itself is not stored, so it can follow the app language.
        updated[index].name = trimmed.isEmpty || trimmed == slot.defaultTitle ? nil
            : String(trimmed.prefix(MedicationSlotSetting.maxNameLength))
        try updateSlots(updated)
    }

    private func updateSlots(_ updated: [MedicationSlotSetting]) throws {
        guard loadError == nil else { throw StorageError.unavailable }
        guard updated != slots else { return }
        guard MedicationSlotSetting.isValidSet(updated) else { throw StorageError.invalidEntry }
        try write(MedicationArchive(slots: updated, days: days))
    }

    /// Replaces slots and marks with those from a validated backup. Works
    /// while the current file is unreadable; the old file is copied aside first.
    @discardableResult
    func restore(_ archive: MedicationArchive, now: Date = .now) throws -> URL? {
        try archive.validate()
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var aside: URL?
        if manager.fileExists(atPath: fileURL.path) {
            let stamp = Int(now.timeIntervalSince1970)
            let suffix = UUID().uuidString.prefix(8)
            let copy = folder.appendingPathComponent("medication-before-restore-\(stamp)-\(suffix).json")
            try manager.copyItem(at: fileURL, to: copy)
            aside = copy
        }
        try write(archive)
        loadError = nil
        return aside
    }

    /// «Удалить все данные»: removes every mark (slot names and settings stay)
    /// and the copies kept before restores.
    func deleteAll() throws {
        try write(MedicationArchive(slots: loadError == nil ? slots : MedicationSlotSetting.defaults, days: []))
        loadError = nil
        let folder = fileURL.deletingLastPathComponent()
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where file.hasPrefix("medication-before-restore-") {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    private func write(_ archive: MedicationArchive) throws {
        let data = try archive.encoded()
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: storageWriteOptions)
        // Publish only after a successful disk write.
        slots = archive.slots
        days = archive.days.sorted { $0.dayKey > $1.dayKey }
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
            Text("Таблетки").font(.title3.bold())
            if let loadError = medications.loadError {
                Text(loadError).font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Повторить загрузку") { medications.reload() }
            } else {
                let slots = medications.enabledSlots
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                         count: slots.count == 1 ? 1 : 2), spacing: 10) {
                    ForEach(slots) { setting in
                        slotButton(setting)
                    }
                }
                Text("Отмечайте уже выполненный приём по своему назначению. Пустая отметка не означает, что таблетки не приняты.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .confirmationDialog("Снять отметку о приёме?",
            isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
            titleVisibility: .visible, presenting: clearing) { slot in
                Button("Снять отметку", role: .destructive) { setTaken(false, slot: slot) }
            } message: { slot in
                Text("Будет снята отметка «\(medications.slots.first { $0.slot == slot }?.title ?? slot.defaultTitle)» за выбранный день.")
            }
        .alert("Не удалось сохранить отметку",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func slotButton(_ setting: MedicationSlotSetting) -> some View {
        let slot = setting.slot
        let markedAt = medications.day(for: date)?.markedAt(slot)
        let taken = markedAt != nil
        return Button {
            if taken { clearing = slot } else { setTaken(true, slot: slot) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: taken ? "checkmark" : "circle")
                    .font(.body.weight(taken ? .heavy : .regular))
                VStack(alignment: .leading, spacing: 2) {
                    Text(setting.title).font(.body.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(markedAt.map { String(localized: "в \($0.formatted(.dateTime.hour().minute()))") } ?? String(localized: "не отмечено"))
                        .font(.footnote)
                        .foregroundStyle(taken ? Theme.greenText : Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(taken ? Theme.greenText : Color.primary)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(taken ? Theme.greenTint : Theme.surface,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(taken ? Color.clear : Theme.buttonBorder, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("medication.\(slot.rawValue)")
        .accessibilityLabel("Таблетки: \(setting.title), \(taken ? "приём отмечен" : "не отмечено")")
        .accessibilityHint(taken ? String(localized: "Снять отметку с подтверждением") : String(localized: "Отметить уже выполненный приём"))
    }

    private func setTaken(_ taken: Bool, slot: MedicationSlot) {
        do {
            try medications.setTaken(taken, slot: slot, date: date)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Settings → Таблетки: show 1–4 slots and give each one its own name.
@MainActor
struct MedicationSlotsView: View {
    @EnvironmentObject private var medications: MedicationStore
    @State private var names: [MedicationSlot: String] = [:]
    @State private var error: String?
    @FocusState private var focused: MedicationSlot?

    var body: some View {
        Form {
            if let loadError = medications.loadError {
                Section {
                    Text(loadError).foregroundStyle(.secondary)
                    Button("Повторить загрузку") { medications.reload() }
                }
            } else {
                Section {
                    ForEach(medications.slots) { setting in
                        HStack(spacing: 12) {
                            Image(systemName: "pencil")
                                .font(.footnote).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            TextField(setting.slot.defaultTitle, text: Binding(
                                get: { names[setting.slot] ?? setting.title },
                                set: { names[setting.slot] = String($0.prefix(MedicationSlotSetting.maxNameLength)) }
                            ))
                            .focused($focused, equals: setting.slot)
                            .submitLabel(.done)
                            .onSubmit { commitName(setting.slot) }
                            .foregroundStyle(setting.enabled ? .primary : .secondary)
                            .accessibilityLabel("Название приёма")
                            .accessibilityIdentifier("pills.name.\(setting.slot.rawValue)")
                            Toggle("Показывать «\(setting.title)»", isOn: Binding(
                                get: { setting.enabled },
                                set: { enabled in perform { try medications.setEnabled(enabled, slot: setting.slot) } }
                            ))
                            .labelsHidden()
                            // The last shown slot stays on: at least one slot is always visible.
                            .disabled(setting.enabled && medications.enabledSlots.count == 1)
                            .accessibilityIdentifier("pills.enabled.\(setting.slot.rawValue)")
                        }
                        .frame(minHeight: 44)
                    }
                } header: {
                    Text("Приёмы в день")
                } footer: {
                    Text("Включите от одного до четырёх приёмов. Нажмите на название, чтобы изменить его; пустое название возвращает стандартное. Выключенный приём не удаляет прошлые отметки: они остаются в резервной копии и CSV.")
                }
            }
        }
        .v2Background()
        .navigationTitle("Таблетки")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: focused) { previous, _ in
            if let previous { commitName(previous) }
        }
        .onDisappear {
            for slot in names.keys { commitName(slot) }
        }
        .alert("Не удалось сохранить",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func commitName(_ slot: MedicationSlot) {
        guard let name = names[slot] else { return }
        perform { try medications.rename(slot, to: name) }
        names[slot] = nil
    }

    private func perform(_ change: () throws -> Void) {
        do { try change() } catch { self.error = error.localizedDescription }
    }
}
