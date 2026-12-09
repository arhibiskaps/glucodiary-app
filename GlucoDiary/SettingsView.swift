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
    @Environment(\.openURL) private var openURL
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @AppStorage(InsulinCalculator.Key.enabled) private var calculatorEnabled = true
    @AppStorage(InsulinCalculator.Key.defaultCoefficient) private var defaultCoefficient = 0.0
    @AppStorage(InsulinCalculator.Key.roundingStep) private var roundingStep = 0.0
    @State private var editCoefficient = false
    @State private var editRange = false
    @State private var confirmExport = false
    @State private var showExporter = false
    @State private var exportDocument = CSVDocument(text: "")
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
                SensorSettingsSection()
                SensorAlarmSection()
                Section {
                    HStack {
                        Text("Единицы глюкозы")
                        Spacer()
                        Text("ммоль/л").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Углеводы")
                        Spacer()
                        Text("ХЕ").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Инсулин")
                        Spacer()
                        Text("ед.").foregroundStyle(.secondary)
                    }
                } header: { Text("Единицы") } footer: {
                    Text("ХЕ вводятся напрямую. Автоматического перевода граммов углеводов в ХЕ нет.")
                }
                Section {
                    Button {
                        editRange = true
                    } label: {
                        LabeledContent("Диапазон глюкозы",
                                       value: "\(NumberInput.display(low))–\(NumberInput.display(high))")
                    }
                } header: { Text("Отображение отчётов") } footer: {
                    Text("Начальные границы 3,9–10,0 взяты из ваших референсов и не являются персональным назначением. Установите границы, согласованные с врачом. Изменение пересчитает все отчёты, но не изменит записи.")
                }
                Section {
                    Toggle("Калькулятор в записи", isOn: $calculatorEnabled)
                        .accessibilityIdentifier("settings.calculator")
                    if calculatorEnabled {
                        Button {
                            editCoefficient = true
                        } label: {
                            LabeledContent("Коэффициент по умолчанию",
                                           value: defaultCoefficient > 0
                                               ? "× \(NumberInput.display(defaultCoefficient))" : String(localized: "не задан"))
                        }
                        Picker("Округление дозы", selection: $roundingStep) {
                            Text("Нет").tag(0.0)
                            ForEach(InsulinCalculator.roundingSteps, id: \.self) { step in
                                Text("до \(NumberInput.display(step)) ед.").tag(step)
                            }
                        }
                    }
                } header: { Text("Расчёт инсулина") } footer: {
                    Text("Доза = ХЕ × коэффициент ± коррекция. Коэффициент назначает врач; приложение его не подбирает. Он подставляется в новые записи и меняется в каждой записи отдельно; изменение здесь не пересчитывает сохранённые записи. Коррекцию вы вводите сами, она никогда не рассчитывается по глюкозе. Округление — до ближайшего шага вашей шприц-ручки.")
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
                    LabeledContent("Всего записей", value: String(store.entries.count))
                    Button("Экспортировать дневник в CSV", systemImage: "square.and.arrow.up") {
                        confirmExport = true
                    }
                    .disabled(store.entries.isEmpty)
                    BackupExportButton()
                    RestoreBackupButton()
                } header: { Text("Ваши данные") } footer: {
                    Text("CSV — для просмотра в таблицах. Резервная копия (JSON) — для восстановления дневника на этом или другом устройстве. Обе включают записи показателей, заметки и дозы инсулина; отметки таблеток пока не включены. Файлы не зашифрованы. Вы сами выбираете место сохранения.")
                }
                Section("Конфиденциальность") {
                    Text("Приложение не отправляет данные на сервер и не использует аналитику. Показания сенсора приходят напрямую по Bluetooth и хранятся только на этом iPhone, отдельно от дневника.")
                    Text("Дневник хранится в файле приложения с защитой данных iOS. Системная резервная копия устройства может включать этот файл в зависимости от ваших настроек.")
                    Text("Удаление приложения может удалить дневник. Регулярно сохраняйте резервную копию вне приложения.")
                        .foregroundStyle(.secondary)
                }
                Section("О приложении") {
                    LabeledContent("GlucoDiary", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0")
                    Text("Личный дневник ручных записей, не медицинское изделие. Калькулятор инсулина только применяет ваш коэффициент и вашу коррекцию; рекомендаций по дозам нет. Показания сенсора не проверены и не являются основанием для лечения без глюкометра. Тревоги сенсора — обычные локальные уведомления, не медицинская система оповещения.")
                    Text("Свободная программа под лицензией GNU GPL версии 3. Чтение FreeStyle Libre 2 основано на коде xDrip4iOS (github.com/JohanDegraeve/xdripswift), GPL-3.0.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .v2Background()
            .navigationTitle("Настройки")
            .onAppear { reminders.refresh() }
            .sheet(isPresented: $editRange) { RangeEditor(low: low, high: high) }
            .sheet(isPresented: $editCoefficient) { CoefficientEditor(value: defaultCoefficient) }
            .confirmationDialog("Экспорт медицинских данных",
                                isPresented: $confirmExport, titleVisibility: .visible) {
                Button("Выбрать место сохранения") {
                    exportDocument = CSVDocument(text: CSVExport.make(store.entries))
                    showExporter = true
                }
            } message: {
                Text("В CSV попадут все записи, включая заметки и дозы. Сохранённый файл не зашифрован.")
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
    @State private var document: BackupDocument?
    @State private var error: String?

    var body: some View {
        Button("Сохранить резервную копию (JSON)", systemImage: "externaldrive.badge.plus") {
            do {
                document = BackupDocument(data: try store.backupData())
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
    @State private var showImporter = false
    @State private var pending: PendingRestore?
    @State private var message: String?

    struct PendingRestore: Identifiable {
        let id = UUID()
        let data: Data
        let count: Int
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
                    let entries = try DiaryStore.decode(data)
                    pending = PendingRestore(data: data, count: entries.count)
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
                        try store.restore(from: restore.data)
                        message = String(localized: "Восстановлено записей: \(restore.count).")
                    } catch {
                        message = String(localized: "Восстановление не выполнено, дневник не изменён. \(error.localizedDescription)")
                    }
                }
            } message: { restore in
                Text("В копии \(restore.count) зап. Текущий дневник будет заменён; перед заменой его файл копируется внутри приложения и не удаляется.")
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

private struct CoefficientEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(InsulinCalculator.Key.defaultCoefficient) private var saved = 0.0
    @State private var text: String

    init(value: Double) {
        _text = State(initialValue: NumberInput.editable(value > 0 ? value : nil))
    }

    private var parsed: Double? {
        guard let value = NumberInput.parse(text), value > 0,
              value <= InsulinCalculator.maxCoefficient else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("×").font(.title).foregroundStyle(.secondary)
                        NativeDecimalField(text: $text, placeholder: NumberInput.placeholder(1.5),
                                           label: String(localized: "Коэффициент по умолчанию"),
                                           identifier: "settings.coefficient")
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                } header: { Text("Коэффициент по умолчанию") } footer: {
                    Text("Сколько единиц инсулина на 1 ХЕ, например 1,5: 4 ХЕ × 1,5 = 6 ед. Используйте значение, назначенное врачом. Допустимо больше 0 и не больше \(NumberInput.display(InsulinCalculator.maxCoefficient)).")
                }
                if !text.isEmpty, parsed == nil {
                    Text("Введите число больше 0 и не больше \(NumberInput.display(InsulinCalculator.maxCoefficient)), например 1,5.")
                        .font(.footnote).foregroundStyle(.red)
                }
                Section {
                    Button("Не использовать коэффициент", role: .destructive) {
                        saved = 0
                        dismiss()
                    }
                }
            }
            .navigationTitle("Коэффициент")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard let parsed else { return }
                        saved = parsed
                        dismiss()
                    }.disabled(parsed == nil)
                }
            }
        }
    }
}

private struct RangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(RangeSettings.lowKey) private var savedLow = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var savedHigh = RangeSettings.defaultHigh
    @State private var lowStep: Int
    @State private var highStep: Int

    init(low: Double, high: Double) {
        let startLow = max(1, min(999, Int((low * 10).rounded())))
        let startHigh = max(startLow + 1, min(1000, Int((high * 10).rounded())))
        _lowStep = State(initialValue: startLow)
        _highStep = State(initialValue: startHigh)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Нижняя граница, ммоль/л") {
                    Picker("Нижняя граница", selection: $lowStep) {
                        ForEach(1..<1000, id: \.self) { step in
                            Text(NumberInput.display(Double(step) / 10, digits: 1)).tag(step)
                        }
                    }
                    .pickerStyle(.wheel).frame(height: 150).clipped()
                    .accessibilityIdentifier("range.lowerWheel")
                }
                Section("Верхняя граница, ммоль/л") {
                    Picker("Верхняя граница", selection: $highStep) {
                        ForEach(2...1000, id: \.self) { step in
                            Text(NumberInput.display(Double(step) / 10, digits: 1)).tag(step)
                        }
                    }
                    .pickerStyle(.wheel).frame(height: 150).clipped()
                    .accessibilityIdentifier("range.upperWheel")
                }
                Section {
                    Text("Выбрано: \(NumberInput.display(Double(lowStep) / 10))–\(NumberInput.display(Double(highStep) / 10)) ммоль/л")
                    Text("Шаг 0,1 ммоль/л. Используйте согласованные с врачом значения. При пересечении границ второе колесо автоматически сдвинется на один шаг. Технический предел 100 не является медицинской рекомендацией.")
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
                        savedLow = Double(lowStep) / 10
                        savedHigh = Double(highStep) / 10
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
