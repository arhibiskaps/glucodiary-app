import SwiftUI
import UniformTypeIdentifiers
import UIKit
import UserNotifications

struct CSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var reminders: ReminderManager
    @EnvironmentObject private var medications: MedicationStore
    @Environment(\.openURL) private var openURL
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @AppStorage(GlucoseUnit.key) private var glucoseUnit = GlucoseUnit.mmol
    @AppStorage(CarbUnit.key) private var carbUnit = CarbUnit.breadUnits
    @State private var editRange = false
    @State private var confirmExport = false
    @State private var showExporter = false
    @State private var exportDocument = CSVDocument(text: "")
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Глюкоза", selection: $glucoseUnit) {
                        ForEach(GlucoseUnit.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.glucoseUnit")
                    Picker("Углеводы", selection: $carbUnit) {
                        ForEach(CarbUnit.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.carbUnit")
                    HStack {
                        Text("Инсулин")
                        Spacer()
                        Text("ед.").foregroundStyle(.secondary)
                    }
                } header: { Text("Единицы") } footer: {
                    Text("Глюкоза хранится в ммоль/л и только показывается в выбранных единицах (1 ммоль/л = 18,016 мг/дл), поэтому переключение не меняет записи. Углеводы сохраняются так, как введены: ХЕ и граммы не пересчитываются друг в друга.")
                }
                Section {
                    Button {
                        editRange = true
                    } label: {
                        LabeledContent("Диапазон глюкозы",
                                       value: "\(glucoseUnit.display(low, digits: 1))–\(glucoseUnit.display(high, digits: 1)) \(glucoseUnit.label)")
                    }
                } header: { Text("Отображение отчётов") } footer: {
                    Text("Начальные границы 3,9–10,0 ммоль/л (70–180 мг/дл) взяты из ваших референсов и не являются персональным назначением. Установите границы, согласованные с врачом. Изменение пересчитает все отчёты, но не изменит записи.")
                }
                Section {
                    Toggle("Напоминать через 3 часа", isOn: Binding(
                        get: { reminders.isEnabled },
                        set: { reminders.setEnabled($0) }
                    ))
                    .disabled(reminders.isRequestingPermission)
                    .accessibilityIdentifier("settings.threeHourReminder")

                    if reminders.isRequestingPermission {
                        ProgressView("Запрос разрешения…")
                    } else if reminders.isEnabled {
                        if reminders.authorization == .denied {
                            Text("Уведомления запрещены в настройках iOS.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("Открыть настройки iOS") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(url)
                                }
                            }
                        } else if reminders.authorization == .notDetermined {
                            Button("Разрешить уведомления") { reminders.setEnabled(true) }
                        } else if reminders.isAuthorized {
                            ReminderScheduleLabel(date: reminders.nextReminderDate)
                        }
                    }
                    if let error = reminders.error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                        Button("Повторить планирование") { reminders.refresh() }
                    }
                } header: { Text("Напоминание") } footer: {
                    Text("Одно локальное уведомление через 3 часа от времени последней записи. Новая запись переносит напоминание. Если 3 часа уже прошли, старое уведомление не отправляется заново. Текст не содержит глюкозу, ХЕ или дозы. Доставка и звук зависят от настроек iOS; это не медицинская тревога.")
                }
                Section {
                    NavigationLink {
                        MedicationSlotsView()
                    } label: {
                        LabeledContent("Приёмы таблеток",
                                       value: String(medications.enabledSlots.count))
                    }
                    .accessibilityIdentifier("settings.pills")
                } header: { Text("Таблетки") } footer: {
                    Text("От одного до четырёх приёмов в день, с вашими названиями.")
                }
                Section {
                    LabeledContent("Всего записей", value: String(store.entries.count))
                    Button("Экспортировать дневник в CSV", systemImage: "square.and.arrow.up") {
                        confirmExport = true
                    }
                    .disabled(store.entries.isEmpty)
                    BackupExportButton()
                    RestoreBackupButton()
                } header: { Text("Ваши данные") } footer: {
                    Text("CSV — для просмотра в таблицах. Резервная копия (JSON) — для восстановления дневника на этом или другом устройстве. Обе включают записи показателей, заметки, дозы инсулина и отметки таблеток. Файлы не зашифрованы. Вы сами выбираете место сохранения.")
                }
                Section("Конфиденциальность") {
                    Text("Приложение не отправляет данные на сервер, не использует аналитику и не подключается к датчику.")
                    Text("Дневник хранится в файле приложения с защитой данных iOS. Системная резервная копия устройства может включать этот файл в зависимости от ваших настроек.")
                    Text("Удаление приложения может удалить дневник. Регулярно сохраняйте резервную копию вне приложения.")
                        .foregroundStyle(.secondary)
                }
                Section("О приложении") {
                    LabeledContent("GlucoDiary", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4")
                    Text("Личный дневник ручных записей, не медицинское изделие. Нет расчёта доз, тревог об опасной глюкозе, фонового мониторинга и экстренных уведомлений.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .v2Background()
            .navigationTitle("Настройки")
            .onAppear { reminders.refresh() }
            .sheet(isPresented: $editRange) { RangeEditor(low: low, high: high) }
            .confirmationDialog("Экспорт медицинских данных",
                                isPresented: $confirmExport, titleVisibility: .visible) {
                Button("Выбрать место сохранения") {
                    exportDocument = CSVDocument(text: CSVExport.make(store.entries,
                                                                      medication: medications.loadError == nil ? medications.archive : nil))
                    showExporter = true
                }
            } message: {
                Text("В CSV попадут все записи, включая заметки и дозы, и отметки таблеток. Таблица на английском: точка в числах, запятая между столбцами. Сохранённый файл не зашифрован.")
            }
            .fileExporter(isPresented: $showExporter, document: exportDocument,
                          contentType: .commaSeparatedText,
                          defaultFilename: "GlucoDiary-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in
                if case .failure(let error) = result {
                    // Cancelling the system picker is not a failed write.
                    if (error as NSError).code != NSUserCancelledError {
                        exportError = error.localizedDescription
                    }
                }
            }
            .alert("Не удалось экспортировать",
                   isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(exportError ?? "") }
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Has its own exporter so it does not compete with the CSV exporter.
@MainActor
private struct BackupExportButton: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var medications: MedicationStore
    @State private var document: BackupDocument?
    @State private var error: String?

    var body: some View {
        Button("Сохранить резервную копию (JSON)", systemImage: "externaldrive.badge.plus") {
            do {
                // backupData() refuses while the diary file is unreadable.
                _ = try store.backupData()
                guard medications.loadError == nil else { throw StorageError.unavailable }
                document = BackupDocument(data: try DiaryBackup(entries: store.entries,
                                                                medication: medications.archive).encoded())
            } catch {
                self.error = error.localizedDescription
            }
        }
        .disabled(store.entries.isEmpty)
        .fileExporter(isPresented: Binding(get: { document != nil }, set: { if !$0 { document = nil } }),
                      document: document, contentType: .json,
                      defaultFilename: "GlucoDiary-backup-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                self.error = error.localizedDescription
            }
        }
        .alert("Не удалось сохранить копию",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}

/// Picks a backup, validates it, shows what will change, and only then
/// replaces the diary. Also offered on the "diary not loaded" screen.
@MainActor
struct RestoreBackupButton: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var medications: MedicationStore
    @State private var showImporter = false
    @State private var pending: PendingRestore?
    @State private var message: String?

    struct PendingRestore: Identifiable {
        let id = UUID()
        let backup: DiaryBackup
        var count: Int { backup.entries.count }
    }

    var body: some View {
        Button("Восстановить из резервной копии", systemImage: "arrow.counterclockwise") {
            showImporter = true
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    pending = PendingRestore(backup: try DiaryBackup.decode(data))
                } catch {
                    message = String(localized: "Файл не является резервной копией дневника или повреждён. \(error.localizedDescription)")
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    message = error.localizedDescription
                }
            }
        }
        .confirmationDialog("Заменить дневник резервной копией?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { restore in
                Button("Заменить (\(restore.count) зап.)", role: .destructive) {
                    do {
                        try store.restore(from: restore.backup.diaryData())
                    } catch {
                        message = String(localized: "Восстановление не выполнено, дневник не изменён. \(error.localizedDescription)")
                        return
                    }
                    guard let medication = restore.backup.medication else {
                        message = String(localized: "Восстановлено записей: \(restore.count). В этой копии нет отметок таблеток, текущие отметки не изменены.")
                        return
                    }
                    do {
                        try medications.restore(medication)
                        message = String(localized: "Восстановлено записей: \(restore.count), отметок таблеток: \(restore.backup.pillMarkCount).")
                    } catch {
                        message = String(localized: "Записи восстановлены (\(restore.count)), но отметки таблеток не удалось восстановить; текущие отметки не изменены. \(error.localizedDescription)")
                    }
                }
            } message: { restore in
                Text(restore.backup.medication == nil
                     ? String(localized: "В копии \(restore.count) зап. и нет отметок таблеток. Текущий дневник будет заменён, отметки таблеток останутся. Перед заменой файл копируется внутри приложения и не удаляется.")
                     : String(localized: "В копии \(restore.count) зап. и \(restore.backup.pillMarkCount) отметок таблеток. Текущие записи и отметки будут заменены; перед заменой их файлы копируются внутри приложения и не удаляются."))
            }
        .alert("Резервная копия",
               isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}

private struct ReminderScheduleLabel: View {
    let date: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            if let date, date > timeline.date {
                LabeledContent("Следующее напоминание") {
                    Text(date, format: .dateTime.day().month().hour().minute())
                }
            } else {
                Text("Следующее напоминание будет назначено после новой записи.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Wheels step 0,1 mmol/L, or 1 mg/dL. Bounds are saved in mmol/L.
private struct RangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(RangeSettings.lowKey) private var savedLow = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var savedHigh = RangeSettings.defaultHigh
    @State private var lowStep: Int
    @State private var highStep: Int
    private let unit = GlucoseUnit.current

    /// mmol/L: tenths (1 = 0,1 … 1000 = 100,0). mg/dL: whole numbers (2 … 1800).
    private var steps: ClosedRange<Int> { unit == .mmol ? 1...1000 : 2...1800 }
    private func value(_ step: Int) -> Double { unit == .mmol ? Double(step) / 10 : Double(step) }
    private func text(_ step: Int) -> String {
        NumberInput.display(value(step), digits: unit == .mmol ? 1 : 0)
    }

    init(low: Double, high: Double) {
        let unit = GlucoseUnit.current
        let range = unit == .mmol ? 1...1000 : 2...1800
        func step(_ mmol: Double) -> Int {
            let raw = unit == .mmol ? Int((mmol * 10).rounded()) : Int(unit.value(mmol).rounded())
            return max(range.lowerBound, min(range.upperBound, raw))
        }
        let startLow = min(step(low), range.upperBound - 1)
        _lowStep = State(initialValue: startLow)
        _highStep = State(initialValue: max(startLow + 1, step(high)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Нижняя граница, \(unit.label)") {
                    Picker("Нижняя граница", selection: $lowStep) {
                        ForEach(steps.lowerBound..<steps.upperBound, id: \.self) { Text(text($0)).tag($0) }
                    }
                    .pickerStyle(.wheel).frame(height: 150).clipped()
                    .accessibilityIdentifier("range.lowerWheel")
                }
                Section("Верхняя граница, \(unit.label)") {
                    Picker("Верхняя граница", selection: $highStep) {
                        ForEach((steps.lowerBound + 1)...steps.upperBound, id: \.self) { Text(text($0)).tag($0) }
                    }
                    .pickerStyle(.wheel).frame(height: 150).clipped()
                    .accessibilityIdentifier("range.upperWheel")
                }
                Section {
                    Text("Выбрано: \(text(lowStep))–\(text(highStep)) \(unit.label)")
                    Text("Шаг \(unit == .mmol ? String(localized: "0,1 ммоль/л") : String(localized: "1 мг/дл")). Используйте согласованные с врачом значения. При пересечении границ второе колесо автоматически сдвинется на один шаг. Технический предел не является медицинской рекомендацией.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .v2Background()
            .navigationTitle("Диапазон")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard lowStep < highStep else { return }
                        savedLow = unit.mmol(value(lowStep))
                        savedHigh = unit.mmol(value(highStep))
                        dismiss()
                    }.disabled(lowStep >= highStep)
                }
            }
            .onChange(of: lowStep) { _, newValue in
                if highStep <= newValue { highStep = newValue + 1 }
            }
            .onChange(of: highStep) { _, newValue in
                if lowStep >= newValue { lowStep = newValue - 1 }
            }
        }
    }
}
