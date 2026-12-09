import SwiftUI
import UIKit

@MainActor
struct EntryEditor: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var sensorReadings: SensorReadingStore
    @AppStorage(SensorSettings.autofillKey) private var autofillEnabled = true
    @Environment(\.dismiss) private var dismiss
    let existing: DiaryEntry?
    @State private var date: Date
    @State private var glucose: String
    @State private var breadUnits: String
    @State private var insulin: String
    @State private var kind: InsulinKind
    @State private var context: MealContext
    @State private var note: String
    @State private var error: String?
    @State private var showDiscard = false
    @State private var showDelete = false
    @State private var plausibilityWarning: String?
    @AppStorage(InsulinCalculator.Key.enabled) private var calculatorEnabled = true
    @AppStorage(InsulinCalculator.Key.roundingStep) private var roundingStep = 0.0
    @State private var coefficient: String
    @State private var correction: String
    @State private var correctionIsNegative: Bool
    /// Set only by "Подставить"; saved with the entry as a record.
    @State private var applied: InsulinCalculation?
    /// `.sensor` only while "Глюкоза" still holds the value taken from the sensor.
    @State private var glucoseOrigin: GlucoseOrigin?
    /// The text autofill put into "Глюкоза" (to notice a manual change).
    @State private var autofilledText: String?
    @State private var autofilledAt: Date?
    @State private var autofillNote: String?
    @State private var didAutofill = false

    init(existing: DiaryEntry? = nil, initialDate: Date) {
        self.existing = existing
        _date = State(initialValue: existing?.date ?? initialDate)
        _glucose = State(initialValue: NumberInput.editable(existing?.glucose))
        _breadUnits = State(initialValue: NumberInput.editable(existing?.breadUnits))
        _insulin = State(initialValue: NumberInput.editable(existing?.insulin))
        _kind = State(initialValue: existing?.insulinKind ?? .rapid)
        _context = State(initialValue: existing?.context ?? .unspecified)
        _note = State(initialValue: existing?.note ?? "")
        // A saved calculation keeps its own coefficient; only new calculations
        // start from the current default in Settings.
        let saved = existing?.calculation
        let defaultCoefficient = UserDefaults.standard.double(forKey: InsulinCalculator.Key.defaultCoefficient)
        _coefficient = State(initialValue: saved.map { NumberInput.editable($0.coefficient) }
            ?? NumberInput.editable(defaultCoefficient > 0 ? defaultCoefficient : nil))
        _correction = State(initialValue: NumberInput.editable(saved?.correction.map(abs)))
        _correctionIsNegative = State(initialValue: (saved?.correction ?? 0) < 0)
        _applied = State(initialValue: saved)
        _glucoseOrigin = State(initialValue: existing?.glucoseOrigin)
        _autofilledText = State(initialValue: existing?.glucoseOrigin == .sensor
                                ? NumberInput.editable(existing?.glucose) : nil)
    }

    /// Sensor values within 5 minutes of the entry time, inside the range a
    /// Libre reader displays as a number. Never used for anything but "Глюкоза".
    private func sensorValue(near date: Date) -> SensorReading? {
        guard let reading = sensorReadings.nearest(to: date, within: 5 * 60),
              SensorUnits.displayRange.contains(reading.mgdl) else { return nil }
        return reading
    }

    /// New entries only, once, and only into an empty field.
    private func autofillIfNeeded() {
        guard !didAutofill else { return }
        didAutofill = true
        guard existing == nil, autofillEnabled, glucose.isEmpty,
              let reading = sensorValue(near: date) else { return }
        fill(from: reading)
    }

    private func fill(from reading: SensorReading) {
        let text = NumberInput.editable(SensorStats.roundedMmol(reading))
        glucose = text
        autofilledText = text
        autofilledAt = reading.date
        glucoseOrigin = .sensor
        autofillNote = nil
    }

    /// When the time changes, a sensor value follows it (if the user has not edited it).
    private func followDate(_ newDate: Date) {
        guard glucoseOrigin == .sensor, glucose == autofilledText else { return }
        if let reading = sensorValue(near: newDate) {
            fill(from: reading)
        } else {
            glucose = ""
            autofilledText = nil
            autofilledAt = nil
            glucoseOrigin = nil
            autofillNote = String(localized: "Около этого времени нет показаний сенсора. Введите глюкозу вручную.")
        }
    }

    private var liveCalculation: Result<InsulinCalculation, CalculatorError>? {
        InsulinCalculator.calculate(breadUnits: breadUnits, coefficient: coefficient,
                                    correction: correction,
                                    correctionIsNegative: correctionIsNegative,
                                    roundingStep: roundingStep > 0 ? roundingStep : nil)
    }

    /// The calculation is kept only while there is a dose to explain.
    private var savedCalculation: InsulinCalculation? {
        NumberInput.parse(insulin) == nil ? nil : applied
    }

    private var hasChanges: Bool {
        glucose != (existing.map { NumberInput.editable($0.glucose) } ?? autofilledText ?? "")
        || breadUnits != NumberInput.editable(existing?.breadUnits)
        || insulin != NumberInput.editable(existing?.insulin)
        || note != (existing?.note ?? "")
        || context != (existing?.context ?? .unspecified)
        || kind != (existing?.insulinKind ?? .rapid)
        || savedCalculation != existing?.calculation
        || (existing != nil && glucoseOrigin != existing?.glucoseOrigin)
        || (existing.map { date != $0.date } ?? false)
    }

    private var validationError: String? {
        let fields: [(name: String, text: String, isGlucose: Bool)] = [
            (String(localized: "Глюкоза"), glucose, true),
            (String(localized: "ХЕ"), breadUnits, false),
            (String(localized: "Инсулин"), insulin, false)
        ]
        let filled = fields.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !filled.isEmpty else { return String(localized: "Заполните хотя бы один показатель.") }
        for (name, text, isGlucose) in filled {
            guard let value = NumberInput.parse(text) else {
                return String(localized: "\(name): введите неотрицательное число, например 5,5. Не больше 6 знаков после запятой.")
            }
            if value > NumberInput.maximum {
                return String(localized: "\(name): превышен технический предел ввода 1 000 000. Проверьте число.")
            }
            if isGlucose, value == 0 { return String(localized: "Глюкоза должна быть больше нуля.") }
        }
        if date > .now { return String(localized: "Нельзя записать уже выполненное действие будущим временем.") }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            fieldHeader("Глюкоза")
                            Spacer()
                            if glucoseOrigin == .sensor {
                                Label("С сенсора", systemImage: "sensor.tag.radiowaves.forward")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.sensorText)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Theme.sensorTint, in: Capsule())
                            }
                        }
                        numberRow(unit: "ммоль/л", placeholder: NumberInput.placeholder(5.5), value: $glucose,
                                  label: String(localized: "Глюкоза, ммоль/л"), identifier: "entry.glucose", size: 52)
                        if glucoseOrigin == .sensor {
                            Text(autofilledAt.map { "С сенсора, \($0.formatted(date: .omitted, time: .shortened)). Не проверено глюкометром; можно изменить." }
                                 ?? "С сенсора. Не проверено глюкометром; можно изменить.")
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("entry.glucoseFromSensor")
                        } else if let autofillNote {
                            Text(autofillNote).font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                  spacing: 8) {
                            ForEach(MealContext.allCases.filter { $0 != .unspecified }) { value in
                                ChoiceChip(title: value.title, selected: context == value) {
                                    context = context == value ? .unspecified : value
                                }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Когда измерено")
                    }
                    .card()

                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            fieldHeader("Съедено")
                            numberRow(unit: "ХЕ", placeholder: NumberInput.placeholder(2), value: $breadUnits,
                                      label: String(localized: "Съедено, ХЕ"), identifier: "entry.breadUnits", size: 34)
                        }
                        .card()
                        VStack(alignment: .leading, spacing: 8) {
                            fieldHeader("Введено")
                            numberRow(unit: "ед.", placeholder: NumberInput.placeholder(1.5), value: $insulin,
                                      label: String(localized: "Инсулин введён, единиц"), identifier: "entry.insulin", size: 34)
                        }
                        .card()
                    }

                    if calculatorEnabled, let liveCalculation {
                        calculatorCard(liveCalculation)
                    }

                    if !insulin.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                ForEach(InsulinKind.allCases) { value in
                                    ChoiceChip(title: value.shortTitle.prefix(1).uppercased() + value.shortTitle.dropFirst(),
                                               selected: kind == value) { kind = value }
                                        .frame(maxWidth: .infinity)
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Тип инсулина")
                            if let savedCalculation {
                                Text("Расчёт: \(savedCalculation.formula)")
                                    .font(.subheadline).monospacedDigit()
                            }
                            Text("Укажите фактически введённую дозу. Приложение не рекомендует дозы: калькулятор только применяет ваш коэффициент и вашу коррекцию.")
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.horizontal, 4)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        DatePicker("Дата и время", selection: $date, in: ...Date.now)
                            .font(.body)
                        Divider()
                        TextField("Заметка: еда, активность, самочувствие",
                                  text: $note, axis: .vertical)
                            .lineLimit(2...6)
                    }
                    .card()

                    Text(validationError ?? "Можно заполнить одно, два или три поля. Пустое поле означает «не указано», а не ноль.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 4)

                    if existing != nil {
                        Button(role: .destructive) { showDelete = true } label: {
                            Label("Удалить запись", systemImage: "trash")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .foregroundStyle(Theme.red)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .onAppear(perform: autofillIfNeeded)
            .onChange(of: glucose) { _, newValue in
                if glucoseOrigin == .sensor, newValue != autofilledText { glucoseOrigin = nil }
            }
            .onChange(of: date) { _, newValue in followDate(newValue) }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text("Запись сохранится только после нажатия кнопки")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    Button(existing == nil ? "Сохранить" : "Сохранить изменения") { save() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(validationError != nil)
                        .accessibilityIdentifier("entry.save")
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
                .background(Theme.background.opacity(0.97).ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) { Theme.border.frame(height: 1) }
            }
            .navigationTitle(existing == nil ? "Новая запись" : "Изменить запись")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        if hasChanges { showDiscard = true } else { dismiss() }
                    }
                }
            }
            .interactiveDismissDisabled(hasChanges)
            .confirmationDialog("Не сохранять изменения?", isPresented: $showDiscard,
                                titleVisibility: .visible) {
                Button("Не сохранять", role: .destructive) { dismiss() }
            }
            .confirmationDialog("Удалить запись без возможности отмены?", isPresented: $showDelete,
                                titleVisibility: .visible) {
                Button("Удалить", role: .destructive) {
                    guard let existing else { return }
                    do {
                        try store.delete(existing)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
            .confirmationDialog("Сохранить необычное значение?",
                isPresented: Binding(get: { plausibilityWarning != nil },
                                     set: { if !$0 { plausibilityWarning = nil } }),
                titleVisibility: .visible, presenting: plausibilityWarning) { _ in
                    Button("Сохранить как есть") { save(confirmed: true) }
                    Button("Исправить", role: .cancel) {}
                } message: { warning in
                    Text(warning)
                }
            .alert("Не удалось сохранить изменения",
                   isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    /// dose = ХЕ × coefficient ± correction. Nothing reaches "Инсулин введён"
    /// until "Подставить" is pressed, and nothing is stored until "Сохранить".
    @ViewBuilder
    private func calculatorCard(_ live: Result<InsulinCalculation, CalculatorError>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Расчёт инсулина").font(.title3.bold())
                Spacer()
                Text("\(NumberInput.display(NumberInput.parse(breadUnits))) ед. (= ХЕ)")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .accessibilityLabel("Базовая доза: \(NumberInput.display(NumberInput.parse(breadUnits))) ед. (= ХЕ)")
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    fieldHeader("Коэффициент")
                    numberRow(unit: "×", placeholder: NumberInput.placeholder(1, fractionDigits: 0), value: $coefficient,
                              label: String(localized: "Коэффициент (необязательно)"), identifier: "calc.coefficient", size: 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    fieldHeader("Коррекция")
                    numberRow(unit: "ед.", placeholder: NumberInput.placeholder(0, fractionDigits: 0), value: $correction,
                              label: String(localized: "Коррекция (необязательно)"), identifier: "calc.correction", size: 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                ChoiceChip(title: String(localized: "+ добавить"), selected: !correctionIsNegative) { correctionIsNegative = false }
                    .frame(maxWidth: .infinity)
                ChoiceChip(title: String(localized: "− убавить"), selected: correctionIsNegative) { correctionIsNegative = true }
                    .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Коррекция")
            .accessibilityIdentifier("calc.correctionSign")
            switch live {
            case .failure(let error):
                Text(error.message).font(.footnote).foregroundStyle(Theme.redText)
            case .success(let calculation):
                Divider()
                Text(calculation.formula)
                    .font(Theme.number(24)).monospacedDigit()
                    .accessibilityIdentifier("calc.formula")
                if calculation.isClampedToZero {
                    Label("Коррекция больше базовой дозы. Доза не может быть меньше 0, показан 0.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.orangeText)
                }
                if let applied, applied != calculation {
                    Text("Подставлен прежний расчёт (\(applied.formula)). После изменения нажмите «Подставить» ещё раз или исправьте дозу вручную.")
                        .font(.footnote).foregroundStyle(Theme.orangeText)
                }
                Button {
                    insulin = NumberInput.editable(calculation.result)
                    applied = calculation
                } label: {
                    Label("Подставить \(NumberInput.display(calculation.result)) ед.",
                          systemImage: "arrow.up.doc")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.blueText)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Theme.blueTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("calc.apply")
            }
            Text("ХЕ × коэффициент ± коррекция. Коэффициент и коррекцию задаёте вы; приложение их не подбирает и не рассчитывает по глюкозе. Доза попадает в запись только после «Подставить» и «Сохранить». Перед введением проверьте дозу сами.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        .card()
    }

    private func fieldHeader(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.body).foregroundStyle(Theme.secondaryText)
    }

    private func numberRow(unit: LocalizedStringKey, placeholder: String, value: Binding<String>,
                           label: String, identifier: String, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            NativeDecimalField(text: value, placeholder: placeholder, label: label,
                               identifier: identifier, pointSize: size)
                .frame(maxWidth: .infinity, minHeight: size * 1.25)
                .id(identifier)
            Text(unit).font(.title3).foregroundStyle(Theme.secondaryText)
                .fixedSize()
        }
    }

    /// Unusual values (likely typos such as 55 instead of 5,5) are allowed,
    /// but only after an explicit confirmation.
    private func save(confirmed: Bool = false) {
        guard validationError == nil else { return }
        let entry = DiaryEntry(
            id: existing?.id ?? UUID(), date: date,
            glucose: NumberInput.parse(glucose),
            breadUnits: NumberInput.parse(breadUnits),
            insulin: NumberInput.parse(insulin),
            insulinKind: kind, context: context,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            calculation: savedCalculation,
            glucoseOrigin: NumberInput.parse(glucose) == nil ? nil : glucoseOrigin
        )
        if !confirmed, let warning = Plausibility.warning(for: entry) {
            plausibilityWarning = warning
            return
        }
        do {
            try store.save(entry)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Each row owns an independent UITextField and Binding. Input is not filtered
/// while typing (e.g. "2," is a valid editing state); validation happens above.
@MainActor
struct NativeDecimalField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let label: String
    let identifier: String
    var pointSize: CGFloat = 34

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.keyboardType = .decimalPad
        field.borderStyle = .none
        // Big rounded numerals (design v2), scaled with Dynamic Type.
        let base = UIFont.systemFont(ofSize: pointSize, weight: .heavy)
        let rounded = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: pointSize) } ?? base
        field.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: rounded)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.tintColor = UIColor(Theme.blue)
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)),
                        for: .editingChanged)
        configure(field)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        configure(field)
    }

    private func configure(_ field: UITextField) {
        if field.text != text { field.text = text }
        field.placeholder = placeholder
        field.accessibilityLabel = label
        field.accessibilityIdentifier = identifier
    }

    @MainActor
    final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ sender: UITextField) { text.wrappedValue = sender.text ?? "" }
    }
}

private extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1))
    }
}
