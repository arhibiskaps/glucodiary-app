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
    @EnvironmentObject private var lock: AppLock
    @AppStorage(WidgetShared.showWhenLockedKey) private var widgetShowWhenLocked = false
    @Environment(\.openURL) private var openURL
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @AppStorage(GlucoseUnit.key) private var glucoseUnit = GlucoseUnit.mmol
    @AppStorage(CarbUnit.key) private var carbUnit = CarbUnit.breadUnits
    @State private var editRange = false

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
                    NavigationLink {
                        MyDataView()
                    } label: {
                        LabeledContent("Мои данные", value: String(localized: "\(store.entries.count) зап."))
                    }
                    .accessibilityIdentifier("settings.myData")
                    Toggle("Блокировка \(AppLock.methodName)", isOn: Binding(
                        get: { lock.isEnabled },
                        set: { enabled in Task { await lock.setEnabled(enabled) } }
                    ))
                    .accessibilityIdentifier("settings.appLock")
                    if let error = lock.error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Toggle("Значения в виджетах при заблокированном iPhone", isOn: $widgetShowWhenLocked)
                        .disabled(lock.isEnabled)
                        .accessibilityIdentifier("settings.widgetShowWhenLocked")
                } header: { Text("Данные и конфиденциальность") } footer: {
                    Text("Дневник хранится только на этом iPhone. Приложение не выходит в интернет. Блокировка закрывает дневник каждый раз, когда вы уходите из приложения, и скрывает значения в виджетах. Без блокировки значения в виджетах всё равно скрыты, пока iPhone заблокирован, если не включить показ выше.")
                }
                Section("О приложении") {
                    LabeledContent("GlucoDiary", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4")
                    // A plain link: opens Safari, the app itself makes no request.
                    Link(destination: URL(string: "https://glucodiary.eu")!) {
                        LabeledContent("Сайт", value: "glucodiary.eu")
                    }
                    .accessibilityIdentifier("settings.website")
                    Text("Личный дневник ручных записей, не медицинское изделие. Нет расчёта доз, тревог об опасной глюкозе, фонового мониторинга и экстренных уведомлений.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .v2Background()
            .navigationTitle("Настройки")
            .onAppear { reminders.refresh() }
            .sheet(isPresented: $editRange) { RangeEditor(low: low, high: high) }
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, BackupCrypto.contentType] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Saves a backup, with a password (encrypted) or without (plain JSON).
/// Has its own exporter so it does not compete with the CSV exporter.
@MainActor
struct BackupExportButton: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var medications: MedicationStore
    @State private var choose = false
    @State private var askPassword = false
    @State private var isWorking = false
    @State private var document: BackupDocument?
    @State private var contentType: UTType = .json
    @State private var error: String?

    var body: some View {
        Button("Резервная копия", systemImage: "externaldrive.badge.plus") { choose = true }
            .disabled(isWorking || (store.entries.isEmpty && medications.days.isEmpty))
            .overlay(alignment: .trailing) { if isWorking { ProgressView() } }
            .confirmationDialog("Сохранить резервную копию", isPresented: $choose, titleVisibility: .visible) {
                Button("С паролем (рекомендуется)") { askPassword = true }
                Button("Без пароля") { prepare(password: nil) }
            } message: {
                Text("Файл покинет приложение и будет храниться там, где вы выберете. Копию с паролем никто не откроет без пароля. Копию без пароля сможет прочитать любой, у кого окажется файл.")
            }
            .sheet(isPresented: $askPassword) {
                BackupPasswordSheet(mode: .create) { prepare(password: $0) }
            }
            .fileExporter(isPresented: Binding(get: { document != nil }, set: { if !$0 { document = nil } }),
                          document: document, contentType: contentType,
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

    private func prepare(password: String?) {
        let plain: Data
        do {
            // backupData() refuses while the diary file is unreadable.
            _ = try store.backupData()
            guard medications.loadError == nil else { throw StorageError.unavailable }
            plain = try DiaryBackup(entries: store.entries, medication: medications.archive).encoded()
        } catch {
            self.error = error.localizedDescription
            return
        }
        guard let password else {
            contentType = .json
            document = BackupDocument(data: plain)
            return
        }
        isWorking = true
        Task {
            // Key derivation is deliberately slow; keep it off the main thread.
            let result = await Task.detached { try? BackupCrypto.encrypt(plain, password: password) }.value
            // Let the password sheet finish closing before the save dialog opens.
            try? await Task.sleep(for: .milliseconds(400))
            isWorking = false
            guard let result else {
                error = String(localized: "Не удалось зашифровать копию.")
                return
            }
            contentType = BackupCrypto.contentType
            document = BackupDocument(data: result)
        }
    }
}

/// Picks a backup (plain or password-protected), validates it, shows what
/// will change, and only then replaces the diary. Also offered on the
/// "diary not loaded" screen.
@MainActor
struct RestoreBackupButton: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var medications: MedicationStore
    @State private var showImporter = false
    @State private var encrypted: Data?
    @State private var isWorking = false
    @State private var pending: PendingRestore?
    @State private var outcome: Outcome?

    struct Outcome: Identifiable {
        let id = UUID()
        let success: Bool
        let text: String
        var title: String {
            partial ? String(localized: "Восстановлено частично")
                : success ? String(localized: "Готово! Копия восстановлена") : String(localized: "Не удалось восстановить")
        }
        var partial = false
    }

    /// Shown a moment later, after the closing dialog or sheet is gone;
    /// otherwise iOS can drop the alert.
    private func report(_ text: String, success: Bool, partial: Bool = false) {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            outcome = Outcome(success: success, text: text, partial: partial)
        }
    }

    struct PendingRestore: Identifiable {
        let id = UUID()
        let backup: DiaryBackup
        var count: Int { backup.entries.count }
    }

    var body: some View {
        Button("Восстановить из копии", systemImage: "arrow.counterclockwise") {
            showImporter = true
        }
        .disabled(isWorking)
        .overlay(alignment: .trailing) { if isWorking { ProgressView() } }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json, BackupCrypto.contentType, .data]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    if BackupCrypto.isEncrypted(data) {
                        encrypted = data
                    } else {
                        pending = PendingRestore(backup: try DiaryBackup.decode(data))
                    }
                } catch {
                    report(String(localized: "Файл не является резервной копией дневника или повреждён. \(error.localizedDescription)"), success: false)
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    report(error.localizedDescription, success: false)
                }
            }
        }
        .sheet(isPresented: Binding(get: { encrypted != nil && !isWorking }, set: { if !$0 && !isWorking { encrypted = nil } })) {
            BackupPasswordSheet(mode: .open) { open(with: $0) }
        }
        .confirmationDialog("Заменить дневник резервной копией?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { restore in
                Button("Заменить (\(restore.count) зап.)", role: .destructive) {
                    do {
                        try store.restore(from: restore.backup.diaryData())
                    } catch {
                        report(String(localized: "Восстановление не выполнено, дневник не изменён. \(error.localizedDescription)"), success: false)
                        return
                    }
                    guard let medication = restore.backup.medication else {
                        report(String(localized: "Восстановлено записей: \(restore.count). В этой копии нет отметок таблеток, текущие отметки не изменены."), success: true)
                        return
                    }
                    do {
                        try medications.restore(medication)
                        report(String(localized: "Восстановлено записей: \(restore.count), отметок таблеток: \(restore.backup.pillMarkCount)."), success: true)
                    } catch {
                        report(String(localized: "Записи восстановлены (\(restore.count)), но отметки таблеток не удалось восстановить; текущие отметки не изменены. \(error.localizedDescription)"), success: false, partial: true)
                    }
                }
            } message: { restore in
                Text(restore.backup.medication == nil
                     ? String(localized: "В копии \(restore.count) зап. и нет отметок таблеток. Текущий дневник будет заменён, отметки таблеток останутся. Перед заменой файл копируется внутри приложения и не удаляется.")
                     : String(localized: "В копии \(restore.count) зап. и \(restore.backup.pillMarkCount) отметок таблеток. Текущие записи и отметки будут заменены; перед заменой их файлы копируются внутри приложения и не удаляются."))
            }
        .alert(outcome?.title ?? "",
               isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } }),
               presenting: outcome) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.text) }
        .sensoryFeedback(trigger: outcome?.id) { _, _ in
            outcome.map { $0.success ? .success : .error }
        }
    }

    private func open(with password: String) {
        guard let data = encrypted else { return }
        isWorking = true // Set first, so the closing sheet does not clear `encrypted`.
        Task {
            let result: Result<DiaryBackup, Error> = await Task.detached {
                Result { try DiaryBackup.decode(BackupCrypto.decrypt(data, password: password)) }
            }.value
            try? await Task.sleep(for: .milliseconds(400))
            isWorking = false
            encrypted = nil
            switch result {
            case .success(let backup): pending = PendingRestore(backup: backup)
            case .failure(let error): report(error.localizedDescription, success: false)
            }
        }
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
    private let startSteps: (low: Int, high: Int)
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
        let startHigh = max(startLow + 1, step(high))
        _highStep = State(initialValue: startHigh)
        startSteps = (startLow, startHigh)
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
                        // Unchanged wheels keep the exact stored limits.
                        if lowStep != startSteps.low { savedLow = unit.mmol(value(lowStep)) }
                        if highStep != startSteps.high { savedHigh = unit.mmol(value(highStep)) }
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
