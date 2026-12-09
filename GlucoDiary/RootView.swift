import SwiftUI
import Charts

@MainActor
struct RootView: View {
    @EnvironmentObject private var store: DiaryStore
    var body: some View {
        Group {
            if let error = store.loadError {
                ContentUnavailableView {
                    Label("Дневник не загружен", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("\(error)\nДанные не будут перезаписаны.")
                } actions: {
                    VStack(spacing: 12) {
                        Button("Повторить загрузку") { store.reload() }
                            .buttonStyle(.borderedProminent)
                        if store.storageFileExists {
                            // Lets the unreadable file be saved elsewhere for inspection.
                            ShareLink(item: store.storageURL) {
                                Label("Сохранить копию файла", systemImage: "square.and.arrow.up")
                            }
                        }
                        RestoreBackupButton()
                    }
                }
            } else {
                TabView {
                    DiaryView()
                        .tabItem { Label("Дневник", systemImage: "book.closed") }
                    ReportsView()
                        .tabItem { Label("Отчёты", systemImage: "chart.xyaxis.line") }
                    SettingsView()
                        .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }
                }
            }
        }
    }
}

@MainActor
struct DiaryView: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var sensor: SensorManager
    @EnvironmentObject private var sensorReadings: SensorReadingStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var date = Date.now
    @State private var showNewEntry = false
    @State private var showDatePicker = false
    @State private var editing: DiaryEntry?

    private var entries: [DiaryEntry] {
        DiaryStats.entries(store.entries, ending: date, days: 1)
    }
    private var isToday: Bool { Calendar.current.isDateInToday(date) }
    /// The sensor card leads the screen when a sensor is paired or has sent values.
    private var hasSensor: Bool { sensor.info != nil || sensorReadings.latest != nil }
    private var daySensorReadings: [SensorReading] {
        let start = Calendar.current.startOfDay(for: date)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        return sensorReadings.readings(from: start, to: end)
    }
    private func total(_ keyPath: KeyPath<DiaryEntry, Double?>) -> String {
        let values = entries.compactMap { $0[keyPath: keyPath] }
        return values.isEmpty ? "—" : NumberInput.display(values.reduce(0, +))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    SensorCurrentPanel()
                    LastReadingCard(entries: store.entries, low: low, high: high, compact: hasSensor)
                    DayChartCard(entries: entries, sensor: daySensorReadings, date: date, low: low, high: high)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 10) {
                            MetricTile(title: "Средняя",
                                       value: NumberInput.display(DiaryStats.mean(entries), digits: 1),
                                       unit: "ммоль/л")
                            MetricTile(title: "ХЕ",
                                       value: NumberInput.display(DiaryStats.meanBreadUnits(entries), digits: 1),
                                       unit: "за приём")
                            MetricTile(title: "Инсулин", value: total(\.insulin), unit: "ед. за день")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Text("ХЕ — среднее за приём пищи (записи с ХЕ больше нуля). Инсулин — сумма за день.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 4)
                    }
                    MedicationChecklist(date: date)
                    dayEntries
                    NavigationLink {
                        EntryHistoryView()
                    } label: {
                        HStack {
                            Text("Все записи (\(store.entries.count))")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold))
                        }
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 20)
                        .frame(minHeight: 56)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1))
                    }
                    .accessibilityIdentifier("diary.allEntries")
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .followsToday($date)
            .safeAreaInset(edge: .bottom) {
                Button { showNewEntry = true } label: {
                    Label("Новая запись", systemImage: "plus")
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("diary.quickEntry")
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
                .background(alignment: .top) {
                    // Runs down behind the tab bar, so no content shows between them.
                    Theme.background.opacity(0.97).ignoresSafeArea(edges: .bottom)
                        .overlay(alignment: .top) { Theme.border.frame(height: 1) }
                }
            }
            .sheet(isPresented: $showNewEntry) {
                EntryEditor(initialDate: initialEntryDate)
            }
            .sheet(item: $editing) { entry in
                EntryEditor(existing: entry, initialDate: entry.date)
            }
            .sheet(isPresented: $showDatePicker) {
                NavigationStack {
                    DatePicker("Дата", selection: $date, in: ...Date.now, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .padding(.horizontal)
                        .navigationTitle("Выберите день")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Готово") { showDatePicker = false }
                            }
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Сегодня") { date = .now; showDatePicker = false }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Дневник").font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Button { showDatePicker = true } label: {
                    HStack(spacing: 4) {
                        Text(dayTitle).lineLimit(1).minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold))
                    }
                    .font(.body)
                    .foregroundStyle(isToday ? Theme.secondaryText : Theme.blueText)
                    .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Выбранный день: \(dayTitle). Выбрать другой день")
            }
            Spacer(minLength: 0)
            DayStepButton(systemImage: "chevron.left", label: "Предыдущий день") { move(-1) }
            DayStepButton(systemImage: "chevron.right", label: "Следующий день") { move(1) }
                .disabled(isToday)
        }
        .padding(.horizontal, 4)
    }

    private var dayTitle: String {
        if isToday { return String(localized: "Сегодня, \(date.formatted(.dateTime.day().month(.wide)))") }
        let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        let text = sameYear
            ? date.formatted(.dateTime.weekday(.wide).day().month(.wide))
            : date.formatted(.dateTime.day().month(.wide).year())
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func move(_ amount: Int) {
        if let newDate = Calendar.current.date(byAdding: .day, value: amount, to: date) {
            date = min(newDate, .now)
        }
    }

    private var dayEntries: some View {
        Panel {
            HStack {
                Text(isToday ? "Записи за сегодня" : "Записи за день").font(.title3.bold())
                Spacer()
                if !entries.isEmpty {
                    Text("\(entries.count) зап.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
            }
            if entries.isEmpty {
                Text(store.entries.isEmpty
                     ? "Пока нет записей. Добавьте глюкозу, съеденные ХЕ или уже введённый инсулин."
                     : "За этот день записей нет.")
                    .font(.body).foregroundStyle(Theme.secondaryText)
            } else {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Divider() }
                    Button { editing = entry } label: {
                        DiaryEntryRow(entry: entry, low: low, high: high)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открыть для редактирования")
                }
            }
        }
    }

    private var initialEntryDate: Date {
        if Calendar.current.isDateInToday(date) { return .now }
        let time = Calendar.current.dateComponents([.hour, .minute], from: .now)
        return Calendar.current.date(bySettingHour: time.hour ?? 12,
                                     minute: time.minute ?? 0, second: 0, of: date) ?? date
    }
}

/// "Последний замер": the latest glucose value, its range, how long ago,
/// and the day streak. Recomputed from saved timestamps once a minute.
private struct LastReadingCard: View {
    let entries: [DiaryEntry]
    let low: Double
    let high: Double
    /// Smaller numerals when the sensor card above already shows the big number.
    var compact = false

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            let streak = DiaryStats.streak(entries, now: now)
            let reading = entries.first { $0.glucose != nil && $0.date <= now }
            let latest = entries.first { $0.date <= now }
            let hasEntryToday = entries.contains {
                $0.date <= now && Calendar.current.isDate($0.date, inSameDayAs: now)
            }
            Panel {
                HStack {
                    Text(compact ? "Ручной замер" : "Последний замер")
                        .font(.body).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    if streak > 0 {
                        Label(DiaryText.daysInARow(streak), systemImage: "calendar")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.blueText)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Theme.blueTint, in: Capsule())
                    }
                }
                if let reading, let glucose = reading.glucose {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(NumberInput.display(glucose))
                            .font(Theme.number(compact ? 40 : 68)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                        Text("ммоль/л").font(compact ? .body : .title3).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { readingFooter(reading, glucose: glucose, now: now) }
                        VStack(alignment: .leading, spacing: 8) { readingFooter(reading, glucose: glucose, now: now) }
                    }
                    if let latest, latest.id != reading.id {
                        Text("Последняя запись: \(DiaryText.ago(latest.date, now: now))")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                } else {
                    Text("Пока нет замеров").font(Theme.number(compact ? 24 : 34))
                    Text(latest == nil
                         ? "Нажмите «Новая запись», чтобы добавить первый замер."
                         : "Последняя запись: \(DiaryText.ago(latest!.date, now: now)). В ней нет глюкозы.")
                        .font(.body).foregroundStyle(Theme.secondaryText)
                }
                if streak > 0, !hasEntryToday {
                    Text("Сегодня ещё нет записи. Серия сохранится, если добавить её до конца дня.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func readingFooter(_ reading: DiaryEntry, glucose: Double, now: Date) -> some View {
        RangeChip(value: glucose, low: low, high: high)
        Text(DiaryText.ago(reading.date, now: now))
            .font(.body).foregroundStyle(Theme.secondaryText)
    }
}

/// The selected day's readings: range band, neutral line, coloured dots.
private struct DayChartCard: View {
    let entries: [DiaryEntry]
    var sensor: [SensorReading] = []
    let date: Date
    let low: Double
    let high: Double
    @State private var showInfo = false

    private var readings: [DiaryEntry] {
        entries.filter { $0.glucose != nil }.sorted { $0.date < $1.date }
    }
    private var start: Date { Calendar.current.startOfDay(for: date) }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: start)! }
    private var upper: Double {
        max(high + 2, (readings.compactMap(\.glucose).max() ?? high) + 1.5, (sensor.map(\.mmol).max() ?? 0) + 1)
    }
    /// Sensor values split at gaps, so the line never bridges missing data.
    private var sensorSegments: [(id: String, date: Date, mmol: Double, segment: Int)] {
        var segment = 0
        var previous: Date?
        return sensor.sorted { $0.date < $1.date }.map { reading in
            if let previous, reading.date.timeIntervalSince(previous) > SensorStats.gapThreshold { segment += 1 }
            previous = reading.date
            return (reading.id, reading.date, reading.mmol, segment)
        }
    }

    var body: some View {
        Panel(spacing: 10) {
            HStack {
                Text(Calendar.current.isDateInToday(date) ? "Сегодня" : "Глюкоза за день")
                    .font(.title3.bold())
                Spacer()
                Button { showInfo = true } label: {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(width: 44, height: 44)
                }
                .padding(.vertical, -10).padding(.trailing, -10)
                .accessibilityLabel("Как читать график")
                .popover(isPresented: $showInfo) {
                    Text(sensor.isEmpty ? "Каждая точка — отдельный ручной замер; между точками данных нет. Зелёная полоса — ваш диапазон из настроек (\(NumberInput.display(low))–\(NumberInput.display(high)) ммоль/л). Цвет точки повторяет подпись: зелёный — в диапазоне, оранжевый — выше, красный — ниже." : "Фиолетовая линия — показания сенсора (не проверены глюкометром); разрыв линии — нет данных. Точки — ваши ручные замеры, цвет точки повторяет подпись: зелёный — в диапазоне, оранжевый — выше, красный — ниже. Зелёная полоса — ваш диапазон из настроек (\(NumberInput.display(low))–\(NumberInput.display(high)) ммоль/л).")
                        .font(.body).padding(20)
                        .frame(idealWidth: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .presentationCompactAdaptation(.popover)
                }
            }
            if readings.isEmpty && sensor.isEmpty {
                Text("Нет замеров глюкозы за этот день.")
                    .font(.body).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                chart
                    .frame(height: sensor.isEmpty ? 130 : 160)
                    .accessibilityElement()
                    .accessibilityLabel(summary)
                if !sensor.isEmpty {
                    HStack(spacing: 16) {
                        Label("Сенсор", systemImage: "line.diagonal").foregroundStyle(Theme.sensorText)
                        if !readings.isEmpty {
                            Label("Ручной замер", systemImage: "circle.fill").foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            RectangleMark(xStart: .value("Начало", start), xEnd: .value("Конец", end),
                          yStart: .value("Нижняя граница", low), yEnd: .value("Верхняя граница", high))
                .foregroundStyle(Theme.greenTint)
            if sensor.isEmpty {
                ForEach(readings) { entry in
                    LineMark(x: .value("Время", entry.date), y: .value("Глюкоза", entry.glucose ?? 0))
                        .foregroundStyle(Theme.chartLine)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                }
            } else {
                ForEach(sensorSegments, id: \.id) { point in
                    LineMark(x: .value("Время", point.date), y: .value("Сенсор", point.mmol),
                             series: .value("Отрезок", point.segment))
                        .foregroundStyle(Theme.sensor)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(readings) { entry in
                let value = entry.glucose ?? 0
                PointMark(x: .value("Время", entry.date), y: .value("Глюкоза", value))
                    .symbol {
                        Circle().fill(Theme.glucoseColor(value, low: low, high: high))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Theme.surface, lineWidth: 2.5))
                    }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...upper)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                AxisValueLabel {
                    if let time = value.as(Date.self) {
                        Text(String(format: "%02d:00", Calendar.current.component(.hour, from: time)))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [low, high]) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(NumberInput.display(number)).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    private var summary: String {
        let values = readings.compactMap(\.glucose)
        let inRange = values.filter { $0 >= low && $0 <= high }.count
        let above = values.filter { $0 > high }.count
        let below = values.filter { $0 < low }.count
        let manual = String(localized: "Глюкоза за день: замеров \(values.count), в диапазоне \(inRange), выше \(above), ниже \(below)")
        return sensor.isEmpty ? manual : manual + ". " + String(localized: "Показаний сенсора: \(sensor.count)")
    }
}

/// Russian wording helpers (plurals, "ago"). Replaced by the string catalog
/// when the app is localized.
enum DiaryText {
    /// Plural forms come from the string catalog.
    static func daysInARow(_ n: Int) -> String {
        String(localized: "\(n) дней подряд")
    }

    /// "14:20 · 42 мин назад", or the date for older readings.
    static func ago(_ date: Date, now: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if !Calendar.current.isDate(date, inSameDayAs: now), minutes >= 24 * 60 {
            return date.formatted(.dateTime.day().month().hour().minute())
        }
        if minutes < 1 { return String(localized: "\(time) · только что") }
        if minutes < 60 { return String(localized: "\(time) · \(minutes) мин назад") }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? String(localized: "\(time) · \(hours) ч назад") : String(localized: "\(time) · \(hours) ч \(rest) мин назад")
    }
}

private struct DiaryEntryRow: View {
    let entry: DiaryEntry
    let low: Double
    let high: Double
    var showDate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if showDate {
                        Text(entry.date, format: .dateTime.day().month().hour().minute())
                    } else {
                        Text(entry.date, format: .dateTime.hour().minute())
                    }
                }
                .font(.headline).monospacedDigit()
                if entry.context != .unspecified {
                    Text(entry.context.title).font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) { metrics }
                VStack(alignment: .leading, spacing: 4) { metrics }
            }
            if let glucose = entry.glucose {
                HStack(spacing: 6) {
                    Circle().fill(Theme.glucoseColor(glucose, low: low, high: high))
                        .frame(width: 10, height: 10)
                    Text(Theme.glucoseLabel(glucose, low: low, high: high))
                }
                .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            if !entry.note.isEmpty {
                Text(entry.note).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.leading).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var metrics: some View {
        if let glucose = entry.glucose {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                value(NumberInput.display(glucose), "ммоль/л")
                if entry.glucoseOrigin == .sensor {
                    Image(systemName: "sensor.tag.radiowaves.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.sensorText)
                        .accessibilityLabel("с сенсора")
                }
            }
        }
        if let carbs = entry.breadUnits {
            value(NumberInput.display(carbs), "ХЕ")
        }
        if let insulin = entry.insulin {
            value(NumberInput.display(insulin), "ед. · \(entry.insulinKind.shortTitle)")
        }
    }

    private func value(_ number: String, _ unit: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(number).font(Theme.number(22)).monospacedDigit()
            Text(unit).font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
    }
}

@MainActor
private struct EntryHistoryView: View {
    @EnvironmentObject private var store: DiaryStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var editing: DiaryEntry?

    private var groups: [Date: [DiaryEntry]] {
        Dictionary(grouping: store.entries) { Calendar.current.startOfDay(for: $0.date) }
    }

    var body: some View {
        List {
            ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                Section {
                    ForEach(groups[day] ?? []) { entry in
                        Button { editing = entry } label: {
                            DiaryEntryRow(entry: entry, low: low, high: high)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Изменить или удалить запись")
                    }
                } header: {
                    Text(day, format: .dateTime.day().month(.wide).year())
                }
            }
        }
        .v2Background()
        .overlay {
            if store.entries.isEmpty {
                ContentUnavailableView("Нет записей", systemImage: "book.closed",
                                       description: Text("Все сохранённые записи появятся здесь."))
            }
        }
        .navigationTitle("Все записи")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { entry in
            EntryEditor(existing: entry, initialDate: entry.date)
        }
    }
}
