import SwiftUI
import Charts

private enum ReportKind: String, CaseIterable, Identifiable {
    case daily = "Суточный график" // not localized: identifier
    case profile = "Суточный профиль" // not localized: identifier
    case range = "Измерения в диапазоне" // not localized: identifier
    case average = "Средняя глюкоза" // not localized: identifier
    case outside = "Значения вне нормы" // not localized: identifier
    case a1c = "О HbA1c" // not localized: identifier
    var id: String { rawValue }
    var title: String {
        switch self {
        case .daily: String(localized: "Суточный график")
        case .profile: String(localized: "Суточный профиль")
        case .range: String(localized: "Измерения в диапазоне")
        case .average: String(localized: "Средняя глюкоза")
        case .outside: String(localized: "Значения вне нормы")
        case .a1c: String(localized: "О HbA1c")
        }
    }
}

private enum ReportSource: String, CaseIterable, Identifiable {
    case manual = "Ручные" // not localized: identifier
    case sensor = "Сенсор" // not localized: identifier
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manual: String(localized: "Ручные")
        case .sensor: String(localized: "Сенсор")
        }
    }
}

@MainActor
struct ReportsView: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var sensorReadings: SensorReadingStore
    @State private var source: ReportSource = .manual
    /// Sensor values of the selected period, as entries for the shared statistics.
    @State private var sensorEntries: [DiaryEntry] = []
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var report: ReportKind = .daily
    @State private var date = Date.now
    @State private var days = 7

    private var selectedDays: Int { report == .daily ? 1 : days }
    private var showsSourcePicker: Bool {
        sensorReadings.hasAnyReadings && report != .daily && report != .a1c
    }
    private var usesSensor: Bool { source == .sensor && showsSourcePicker }
    private var entries: [DiaryEntry] {
        usesSensor ? sensorEntries : DiaryStats.entries(store.entries, ending: date, days: selectedDays)
    }
    private var dayStart: Date { Calendar.current.startOfDay(for: date) }
    private var dayEnd: Date { Calendar.current.date(byAdding: .day, value: 1, to: dayStart)! }
    private var daySensorReadings: [SensorReading] {
        sensorReadings.readings(from: dayStart, to: dayEnd)
    }
    private var sensorKey: String {
        "\(dayStart.timeIntervalSince1970)-\(days)-\(sensorReadings.revision)-\(usesSensor)"
    }

    /// Statistics-only view of sensor values. These entries are never saved
    /// to the diary.
    private func loadSensorEntries() {
        guard usesSensor else { sensorEntries = []; return }
        let start = DiaryStats.periodStart(ending: date, days: days)
        sensorEntries = sensorReadings.readings(from: start, to: dayEnd).map {
            DiaryEntry(date: $0.date, glucose: $0.mmol, breadUnits: nil, insulin: nil,
                       insulinKind: .rapid, context: .unspecified, note: "")
        }
    }

    private var unitName: String { usesSensor ? String(localized: "показ.") : String(localized: "зам.") }
    private var measurements: [DiaryEntry] {
        entries.filter { $0.glucose != nil }.sorted { $0.date < $1.date }
    }
    private var buckets: [TimeBucket] { DiaryStats.buckets(entries) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center) {
                        Text("Отчёты").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                    Menu {
                        Picker("Тип отчёта", selection: $report) {
                            ForEach(ReportKind.allCases) { kind in Text(kind.title).tag(kind) }
                        }
                    } label: {
                        HStack {
                            Text(report.title).font(.title3.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.body.weight(.semibold))
                        }
                        .foregroundStyle(Theme.blueText)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 56)
                        .background(Theme.blueTint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .accessibilityLabel("Тип отчёта: \(report.title)")
                    if report != .a1c {
                        DaySelector(date: $date)
                    }
                    if showsSourcePicker {
                        HStack(spacing: 8) {
                            ForEach(ReportSource.allCases) { value in
                                ChoiceChip(title: value.title, selected: source == value) { source = value }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Данные")
                        .accessibilityIdentifier("reports.source")
                    }
                    if report != .daily && report != .a1c {
                        HStack(spacing: 8) {
                            ForEach([7, 14, 30, 90], id: \.self) { count in
                                ChoiceChip(title: String(localized: "\(count) дн."), selected: days == count) { days = count }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Период")
                        Text(periodLabel).font(.subheadline).foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 4)
                    }
                    if report == .a1c {
                        a1cExplanation
                    } else if measurements.isEmpty && (report != .daily || daySensorReadings.isEmpty) {
                        Panel {
                            Label(usesSensor ? "Нет показаний сенсора" : "Нет замеров глюкозы", systemImage: "chart.xyaxis.line")
                                .font(.title3.bold())
                            Text("Выберите другую дату или добавьте показатель в дневнике. Пропуски не считаются нулём.")
                                .foregroundStyle(Theme.secondaryText)
                        }
                    } else {
                        reportContent
                        HStack(alignment: .top, spacing: 10) {
                            if report == .daily {
                                MetricTile(title: "Средняя",
                                           value: NumberInput.display(DiaryStats.mean(entries), digits: 1),
                                           unit: "ммоль/л")
                            }
                            MetricTile(title: usesSensor ? "Показаний" : "Замеров", value: String(measurements.count),
                                       unit: report == .daily ? "за день" : "за период")
                            MetricTile(title: "Дни",
                                       value: String(localized: "\(DiaryStats.coverage(entries)) из \(selectedDays)"),
                                       unit: usesSensor ? "с сенсором" : "с замерами")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        InfoNote(text: usesSensor
                                 ? "Отчёт по показаниям сенсора. \(SensorTexts.unverified) Это не рекомендации по лечению."
                                 : "Отчёты описывают только введённые значения, без показаний сенсора. Это не рекомендации по лечению.")
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .followsToday($date)
            .onChange(of: sensorKey, initial: true) { _, _ in loadSensorEntries() }
        }
    }

    private var periodLabel: String {
        let start = DiaryStats.periodStart(ending: date, days: days)
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        return "\(start.formatted(style)) – \(date.formatted(style))"
    }

    @ViewBuilder private var reportContent: some View {
        switch report {
        case .daily:
            dailyReport
        case .profile:
            profileReport
        case .range:
            rangeReport
        case .average:
            averageReport
        case .outside:
            outsideReport
        case .a1c:
            a1cExplanation
        }
    }

    private var dailyReport: some View {
        Panel {
            Text("Глюкоза · ммоль/л").font(.title3.bold())
            DailyGlucoseChart(entries: measurements, sensor: daySensorReadings, date: date, low: low, high: high)
            if !daySensorReadings.isEmpty {
                HStack(spacing: 16) {
                    Label("Ручной замер", systemImage: "circle.fill").foregroundStyle(Color.primary)
                    Label("Сенсор", systemImage: "line.diagonal").foregroundStyle(Theme.sensorText)
                }
                .font(.subheadline)
            }
            InfoNote(text: daySensorReadings.isEmpty
                     ? "Каждая точка — отдельный ручной замер. Между точками нет данных. Зелёная область показывает диапазон из настроек."
                     : "Точки — ручные замеры (основные данные). Фиолетовая линия — показания сенсора, не проверены; разрыв линии — нет данных более 20 минут. Зелёная область — диапазон из настроек.")
            DisclosureGroup("Значения и время") {
                ForEach(measurements) { entry in
                    HStack {
                        Text(entry.date, format: .dateTime.hour().minute())
                        Spacer()
                        Text("\(NumberInput.display(entry.glucose)) ммоль/л")
                    }
                    .font(.subheadline).padding(.vertical, 4)
                }
            }
        }
    }

    private var profileReport: some View {
        Panel {
            Text("Разброс по времени суток").font(.title3.bold())
            Chart(buckets.filter { $0.mean != nil }) { bucket in
                RuleMark(x: .value("Часы", bucket.label),
                         yStart: .value("Минимум", bucket.minimum ?? 0),
                         yEnd: .value("Максимум", bucket.maximum ?? 0))
                    .foregroundStyle(Theme.blue.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 10, lineCap: .round))
                PointMark(x: .value("Часы", bucket.label),
                          y: .value("Средняя", bucket.mean ?? 0))
                    .foregroundStyle(Theme.blue).symbolSize(55)
            }
            .chartXScale(domain: buckets.map(\.label))
            .chartYAxisLabel("ммоль/л")
            .frame(height: 280)
            .accessibilityHidden(true)
            InfoNote(text: usesSensor
                     ? "Линия: минимум–максимум; точка: среднее в трёхчасовом интервале по показаниям сенсора (не проверены). Это не AGP."
                     : "Линия: минимум–максимум; точка: среднее в трёхчасовом интервале. Это профиль ручных замеров, не AGP и не процентили датчика.")
            bucketTable(showRange: true)
        }
    }

    private var averageReport: some View {
        Panel {
            Text("Среднее по времени суток").font(.title3.bold())
            Chart(buckets.filter { $0.mean != nil }) { bucket in
                BarMark(x: .value("Часы", bucket.label),
                        y: .value("Средняя", bucket.mean ?? 0))
                    .foregroundStyle(Theme.blue)
                    .cornerRadius(4)
            }
            .chartXScale(domain: buckets.map(\.label))
            .chartYAxisLabel("ммоль/л")
            .frame(height: 280)
            .accessibilityHidden(true)
            InfoNote(text: usesSensor
                     ? "Среднее арифметическое показаний сенсора в каждом трёхчасовом интервале. Показания не проверены."
                     : "Среднее арифметическое ручных замеров в каждом трёхчасовом интервале. Отсутствующие значения не включены.")
            bucketTable(showRange: false)
        }
    }

    private var rangeReport: some View {
        let counts = DiaryStats.distribution(entries, low: low, high: high)
        let colors = [Theme.red, Theme.green, Theme.orange]
        let total = counts.first?.total ?? 0
        return Panel {
            Text(usesSensor ? "Показания в диапазоне" : "Замеры в диапазоне").font(.title3.bold())
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(NumberInput.display(counts[1].percent, digits: 0)) %")
                    .font(Theme.number(56)).monospacedDigit()
                Text(usesSensor ? String(localized: "из \(total) показаний") : String(localized: "из \(total) замеров"))
                    .font(.title3).foregroundStyle(Theme.secondaryText)
            }
            .accessibilityElement(children: .combine)
            GeometryReader { proxy in
                HStack(spacing: 3) {
                    ForEach(counts) { item in
                        if item.count > 0 {
                            colors[item.id]
                                .frame(width: max(6, (proxy.size.width - 6) * item.percent / 100))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 16)
            .accessibilityHidden(true)
            VStack(spacing: 12) {
                ForEach(counts) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.id == 0 ? "arrow.down" : item.id == 1 ? "checkmark" : "arrow.up")
                            .font(.footnote.weight(.heavy))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(colors[item.id], in: Circle())
                        Text(item.id == 1 ? "В диапазоне" : item.label)
                            .font(.body.weight(.medium))
                        Spacer()
                        Text("\(NumberInput.display(item.percent, digits: 0)) %")
                            .font(.body.weight(.bold)).monospacedDigit()
                        Text("\(item.count)")
                            .font(.body).monospacedDigit().foregroundStyle(Theme.secondaryText)
                            .frame(minWidth: 28, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            InfoNote(text: usesSensor
                     ? "Доля показаний сенсора (примерно доля времени, если данные без больших пропусков). Показания не проверены. Границы диапазона включены в среднюю категорию."
                     : "Это доля замеров, а не время в диапазоне (TIR). Каждое измерение имеет одинаковый вес. Границы диапазона включены в среднюю категорию.")
        }
    }

    private var outsideReport: some View {
        let counts = DiaryStats.outsideRange(measurements, low: low, high: high)
        let below = counts.reduce(0) { $0 + $1.below }
        let above = counts.reduce(0) { $0 + $1.above }
        let belowName = String(localized: "Ниже")
        let aboveName = String(localized: "Выше")
        return Panel {
            Text("Ниже и выше диапазона").font(.title3.bold())
            Chart(counts) { bucket in
                BarMark(x: .value("Часы", bucket.label),
                        y: .value("Замеров", bucket.below))
                    .foregroundStyle(by: .value("Категория", belowName))
                    .position(by: .value("Категория", belowName))
                    .cornerRadius(3)
                BarMark(x: .value("Часы", bucket.label),
                        y: .value("Замеров", bucket.above))
                    .foregroundStyle(by: .value("Категория", aboveName))
                    .position(by: .value("Категория", aboveName))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale([belowName: Theme.red, aboveName: Theme.orange])
            .chartYScale(domain: 0...max(1, counts.map { max($0.below, $0.above) }.max() ?? 1))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    if let number = value.as(Double.self), number.rounded() == number {
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
            }
            .frame(height: 260)
            .accessibilityHidden(true)
            Text("Всего вне диапазона: \(below + above)").font(.headline)
            Text("Ниже \(NumberInput.display(low)) ммоль/л: \(below)")
                .font(.subheadline)
            Text("Выше \(NumberInput.display(high)) ммоль/л: \(above)")
                .font(.subheadline)
            InfoNote(text: "«Вне нормы» здесь означает вне диапазона из настроек, а не медицинский диагноз. Подсчитываются отдельные замеры, не клинические эпизоды. Значения ровно на границах не включаются.")
            DisclosureGroup("Количество по интервалам") {
                ForEach(counts) { bucket in
                    HStack {
                        Text(bucket.label)
                        Spacer()
                        Text("Ниже: \(bucket.below) · Выше: \(bucket.above)")
                    }.font(.subheadline).padding(.vertical, 4)
                }
            }
        }
    }

    private var a1cExplanation: some View {
        Panel {
            Text("HbA1c не рассчитывается").font(.title2.bold())
            Text("В этой версии нет расчётного A1c из референса: дневник хранит отдельные ручные записи и не выдаёт по ним оценку HbA1c.")
            Text("Лабораторный результат можно сохранить текстом в заметке к записи. Отдельный журнал лабораторных результатов пока не реализован.")
                .foregroundStyle(.secondary)
            InfoNote(text: "Приложение не рекомендует дозы инсулина и не заменяет согласованный с врачом план лечения.")
        }
    }

    private func bucketTable(showRange: Bool) -> some View {
        DisclosureGroup("Таблица значений") {
            ForEach(buckets) { bucket in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(bucket.label)
                        Spacer()
                        Text("\(NumberInput.display(bucket.mean, digits: 2)) ммоль/л")
                    }
                    Text(showRange && !bucket.values.isEmpty
                         ? "Мин. \(NumberInput.display(bucket.minimum)), макс. \(NumberInput.display(bucket.maximum)) · \(bucket.values.count) зам."
                         : "\(bucket.values.count) зам.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.subheadline).padding(.vertical, 4)
            }
        }
    }
}

private struct SensorChartPoint: Identifiable {
    let id: String
    let date: Date
    let mmol: Double
    /// A new segment starts after a gap of more than 15 minutes, so the line never bridges missing data.
    let segment: Int
}

private struct DailyGlucoseChart: View {
    let entries: [DiaryEntry]
    let sensor: [SensorReading]
    let date: Date
    let low: Double
    let high: Double
    private var start: Date { Calendar.current.startOfDay(for: date) }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: start)! }
    private var upper: Double {
        max(high + 2, (entries.compactMap(\.glucose).max() ?? high) + 2, (sensor.map(\.mmol).max() ?? 0) + 1)
    }
    private var sensorPoints: [SensorChartPoint] {
        var segment = 0
        var previous: Date?
        return sensor.sorted { $0.date < $1.date }.map { reading in
            if let previous, reading.date.timeIntervalSince(previous) > SensorStats.gapThreshold { segment += 1 }
            previous = reading.date
            return SensorChartPoint(id: reading.id, date: reading.date, mmol: reading.mmol, segment: segment)
        }
    }

    var body: some View {
        Chart {
            RectangleMark(xStart: .value("Начало", start), xEnd: .value("Конец", end),
                          yStart: .value("Нижняя граница", low),
                          yEnd: .value("Верхняя граница", high))
                .foregroundStyle(Theme.greenTint)
            RuleMark(y: .value("Нижняя граница", low))
                .foregroundStyle(Theme.green.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            RuleMark(y: .value("Верхняя граница", high))
                .foregroundStyle(Theme.green.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            ForEach(sensorPoints) { point in
                LineMark(x: .value("Время", point.date),
                         y: .value("Сенсор", point.mmol),
                         series: .value("Отрезок", point.segment))
                    .foregroundStyle(Theme.sensor.opacity(0.75))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.linear)
            }
            ForEach(entries) { entry in
                if let glucose = entry.glucose {
                    PointMark(x: .value("Время", entry.date),
                              y: .value("Глюкоза", glucose))
                        .foregroundStyle(Theme.glucoseColor(glucose, low: low, high: high))
                        .symbolSize(sensor.isEmpty ? 65 : 90)
                }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...upper)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .frame(height: 300)
        .accessibilityHidden(true)
    }
}
