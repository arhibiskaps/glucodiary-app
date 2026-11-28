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
    @AppStorage("rangeLow") private var low = 3.9
    @AppStorage("rangeHigh") private var high = 10.0
    @State private var editRange = false
    @State private var confirmExport = false
    @State private var showExporter = false
    @State private var exportDocument = CSVDocument(text: "")
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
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
                } header: { Text("Ваши данные") } footer: {
                    Text("Экспорт включает записи показателей, заметки и дозы инсулина. Отметки таблеток в CSV пока не включены. CSV — читаемый, незашифрованный файл. Вы сами выбираете место сохранения.")
                }
                Section("Конфиденциальность") {
                    Text("Приложение не отправляет данные на сервер, не использует аналитику и не подключается к датчику.")
                    Text("Дневник хранится в файле приложения с защитой данных iOS. Системная резервная копия устройства может включать этот файл в зависимости от ваших настроек.")
                    Text("Удаление приложения может удалить дневник. CSV предназначен для просмотра и передачи: обратный импорт в этой версии отсутствует.")
                        .foregroundStyle(.secondary)
                }
                Section("О приложении") {
                    LabeledContent("GlucoDiary", value: "1.3")
                    Text("Личный дневник ручных записей, не медицинское изделие. Нет расчёта доз, тревог об опасной глюкозе, фонового мониторинга и экстренных уведомлений.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Настройки")
            .onAppear { reminders.refresh() }
            .sheet(isPresented: $editRange) { RangeEditor(low: low, high: high) }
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

private struct RangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rangeLow") private var savedLow = 3.9
    @AppStorage("rangeHigh") private var savedHigh = 10.0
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
