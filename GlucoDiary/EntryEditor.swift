import SwiftUI
import UIKit

@MainActor
struct EntryEditor: View {
    @EnvironmentObject private var store: DiaryStore
    @Environment(\.dismiss) private var dismiss
    let existing: DiaryEntry?
    @State private var date: Date
    @State private var glucose: String
    @State private var breadUnits: String
    @State private var carbGrams: String
    @State private var insulin: String
    @State private var kind: InsulinKind
    @State private var context: MealContext
    @State private var note: String
    @State private var error: String?
    @State private var showDiscard = false
    @State private var showDelete = false
    @State private var plausibilityWarning: String?
    /// Fixed while the sheet is open, so a value never changes unit mid-edit.
    private let glucoseUnit = GlucoseUnit.current
    private let carbUnit = CarbUnit.current
    private let initialGlucose: String

    init(existing: DiaryEntry? = nil, initialDate: Date) {
        self.existing = existing
        _date = State(initialValue: existing?.date ?? initialDate)
        initialGlucose = GlucoseUnit.current.editable(existing?.glucose)
        _glucose = State(initialValue: initialGlucose)
        _breadUnits = State(initialValue: NumberInput.editable(existing?.breadUnits))
        _carbGrams = State(initialValue: NumberInput.editable(existing?.carbGrams))
        _insulin = State(initialValue: NumberInput.editable(existing?.insulin))
        _kind = State(initialValue: existing?.insulinKind ?? .rapid)
        _context = State(initialValue: existing?.context ?? .unspecified)
        _note = State(initialValue: existing?.note ?? "")
    }

    private var hasChanges: Bool {
        glucose != initialGlucose
        || breadUnits != NumberInput.editable(existing?.breadUnits)
        || carbGrams != NumberInput.editable(existing?.carbGrams)
        || insulin != NumberInput.editable(existing?.insulin)
        || note != (existing?.note ?? "")
        || context != (existing?.context ?? .unspecified)
        || kind != (existing?.insulinKind ?? .rapid)
        || (existing.map { date != $0.date } ?? false)
    }

    private var validationError: String? {
        let fields: [(String, String)] = [
            (String(localized: "Глюкоза"), glucose), (String(localized: "ХЕ"), breadUnits), (String(localized: "Углеводы"), carbGrams), (String(localized: "Инсулин"), insulin)
        ]
        let filled = fields.filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !filled.isEmpty else { return String(localized: "Заполните хотя бы один показатель.") }
        for (name, text) in filled {
            guard let value = NumberInput.parse(text) else {
                return String(localized: "\(name): введите неотрицательное число, например 5,5. Не больше 6 знаков после запятой.")
            }
            if value > NumberInput.maximum {
                return String(localized: "\(name): превышен технический предел ввода 1 000 000. Проверьте число.")
            }
            if name == String(localized: "Глюкоза"), value == 0 { return String(localized: "Глюкоза должна быть больше нуля.") }
        }
        if date > .now { return String(localized: "Нельзя записать уже выполненное действие будущим временем.") }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 14) {
                        fieldHeader(String(localized: "Глюкоза"))
                        numberRow(unit: glucoseUnit.label, placeholder: glucoseUnit.placeholder, value: $glucose,
                                  label: String(localized: "Глюкоза, \(glucoseUnit.label)"), identifier: "entry.glucose", size: 52)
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
                        carbCard(carbUnit)
                            .card()
                        VStack(alignment: .leading, spacing: 8) {
                            fieldHeader(String(localized: "Введено"))
                            numberRow(unit: String(localized: "ед."), placeholder: NumberInput.display(1.5), value: $insulin,
                                      label: String(localized: "Инсулин введён, единиц"), identifier: "entry.insulin", size: 34)
                        }
                        .card()
                    }
                    // An entry typed in the other carb unit keeps its own field.
                    if showsOtherCarbField {
                        carbCard(carbUnit == .breadUnits ? .grams : .breadUnits)
                            .card()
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
                            Text("Укажите фактически введённую дозу. Приложение не рекомендует и не рассчитывает дозировки.")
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

                    Text(validationError ?? String(localized: "Можно заполнить одно, два или три поля. Пустое поле означает «не указано», а не ноль."))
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
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text("Запись сохранится только после нажатия кнопки")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    Button(existing == nil ? String(localized: "Сохранить") : String(localized: "Сохранить изменения")) { save() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(validationError != nil)
                        .accessibilityIdentifier("entry.save")
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
                .background(Theme.background.opacity(0.97).ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) { Theme.border.frame(height: 1) }
            }
            .navigationTitle(existing == nil ? String(localized: "Новая запись") : String(localized: "Изменить запись"))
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

    private var showsOtherCarbField: Bool {
        carbUnit == .breadUnits ? !carbGrams.isEmpty || existing?.carbGrams != nil
                                : !breadUnits.isEmpty || existing?.breadUnits != nil
    }

    @ViewBuilder
    private func carbCard(_ unit: CarbUnit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldHeader(String(localized: "Съедено"))
            if unit == .breadUnits {
                numberRow(unit: String(localized: "ХЕ"), placeholder: "2", value: $breadUnits,
                          label: String(localized: "Съедено, ХЕ"), identifier: "entry.breadUnits", size: 34)
            } else {
                numberRow(unit: String(localized: "г"), placeholder: "30", value: $carbGrams,
                          label: String(localized: "Съедено, граммов углеводов"), identifier: "entry.carbGrams", size: 34)
            }
        }
    }

    private func fieldHeader(_ title: String) -> some View {
        Text(title).font(.body).foregroundStyle(Theme.secondaryText)
    }

    private func numberRow(unit: String, placeholder: String, value: Binding<String>,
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
            // An unchanged field keeps the stored value exactly (no mg/dL round trip).
            glucose: glucose == initialGlucose ? existing?.glucose
                : NumberInput.parse(glucose).map(glucoseUnit.mmol),
            breadUnits: NumberInput.parse(breadUnits),
            insulin: NumberInput.parse(insulin),
            insulinKind: kind, context: context,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            carbGrams: NumberInput.parse(carbGrams)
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
