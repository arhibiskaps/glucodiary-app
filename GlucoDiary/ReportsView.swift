import SwiftUI
import Charts

private enum ReportKind: String, CaseIterable, Identifiable {
    case daily = "Суточный график"
    case profile = "Суточный профиль"
    case range = "Измерения в диапазоне"
    case average = "Средняя глюкоза"
    case outside = "Значения вне нормы"
    case a1c = "О HbA1c"
    var id: String { rawValue }
}

@MainActor
struct ReportsView: View {
    @EnvironmentObject private var store: DiaryStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var report: ReportKind = .daily
    @State private var date = Date.now
    @State private var days = 7

    private var selectedDays: Int { report == .daily ? 1 : days }
    private var entries: [DiaryEntry] {
        DiaryStats.entries(store.entries, ending: date, days: selectedDays)
    }
    private var measurements: [DiaryEntry] {
        entries.filter { $0.glucose != nil }.sorted { $0.date < $1.date }
    }
    private var buckets: [TimeBucket] { DiaryStats.buckets(entries) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Menu {
                    Picker("Тип отчёта", selection: $report) {
                        ForEach(ReportKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                    }
                } label: {
                    HStack {
                        Spacer()
                        Text(report.rawValue).font(.headline)
                        Image(systemName: "chevron.down").font(.subheadline)
                        Spacer()
                    }
                    .padding(18)
                    .foregroundStyle(.white)
                    .background(Theme.blue)
                }
                .accessibilityLabel("Тип отчёта: \(report.rawValue)")
                DaySelector(date: $date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if report != .daily && report != .a1c {
                            Text(periodLabel).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if report == .a1c {
                            a1cExplanation
                        } else if measurements.isEmpty {
                            ContentUnavailableView(
                                "Нет замеров глюкозы",
                                systemImage: "chart.xyaxis.line",
                                description: Text("Выберите другую дату или добавьте показатель в дневнике. Пропуски не считаются нулём.")
                            )
                        } else {
                            reportContent
                            Panel {
                                HStack(alignment: .top) {
                                    if report == .daily {
                                        MetricValue(title: "Средняя глюкоза",
                                                    value: NumberInput.display(DiaryStats.mean(entries), digits: 2),
                                                    unit: "ммоль/л")
                                    }
                                    MetricValue(title: "Замеров",
                                                value: String(measurements.count),
                                                unit: "за выбранный период")
                                }
                                Text("Дни с замерами: \(DiaryStats.coverage(entries)) из \(selectedDays)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                InfoNote(text: "Отчёты описывают только введённые значения. Это не данные непрерывного мониторинга и не рекомендации по лечению.")
                            }
                        }
                    }
                    .padding(16)
                }
                .background(Theme.background)
                if report != .daily && report != .a1c {
                    Picker("Период", selection: $days) {
                        ForEach([7, 14, 30, 90], id: \.self) { count in
                            Text("\(count) дн.").tag(count)
                        }
                    }
                    .pickerStyle(.segmented).padding(16)
                }
            }
            .navigationTitle("Отчёты")
            .navigationBarTitleDisplayMode(.inline)
            .followsToday($date)
        }
    }

    private var periodLabel: String {
        let start = DiaryStats.periodStart(ending: date, days: days)
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted)
            .locale(Locale(identifier: "ru_RU"))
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
            Text("Глюкоза · ммоль/л").font(.headline)
            DailyGlucoseChart(entries: measurements, date: date, low: low, high: high)
            InfoNote(text: "Каждая точка — отдельный ручной замер. Между точками нет данных. Зелёная область показывает диапазон из настроек.")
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
            Text("Разброс по времени суток").font(.headline)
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
            InfoNote(text: "Линия: минимум–максимум; точка: среднее в трёхчасовом интервале. Это профиль ручных замеров, не AGP и не процентили датчика.")
            bucketTable(showRange: true)
        }
    }

    private var averageReport: some View {
        Panel {
            Text("Среднее по времени суток").font(.headline)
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
            InfoNote(text: "Среднее арифметическое ручных замеров в каждом трёхчасовом интервале. Отсутствующие значения не включены.")
            bucketTable(showRange: false)
        }
    }

    private var rangeReport: some View {
        let counts = DiaryStats.distribution(entries, low: low, high: high)
        return Panel {
            Text("Доля измерений, %").font(.headline)
            Chart(counts) { item in
                BarMark(x: .value("Доля", item.percent),
                        y: .value("Диапазон", item.label))
                    .foregroundStyle(item.id == 0 ? Color.red :
                                        item.id == 1 ? Color.green : Color.orange)
                    .cornerRadius(4)
            }
            .chartXScale(domain: 0...100)
            .frame(height: 240)
            .accessibilityHidden(true)
            ForEach(counts) { item in
                HStack {
                    Text("\(item.label) ммоль/л")
                    Spacer()
                    Text("\(NumberInput.display(item.percent, digits: 1))% · \(item.count) зам.")
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
            InfoNote(text: "Это доля замеров, а не время в диапазоне (TIR). Каждое измерение имеет одинаковый вес. Границы диапазона включены в среднюю категорию.")
        }
    }

    private var outsideReport: some View {
        let counts = DiaryStats.outsideRange(measurements, low: low, high: high)
        let below = counts.reduce(0) { $0 + $1.below }
        let above = counts.reduce(0) { $0 + $1.above }
        return Panel {
            Text("Ниже и выше диапазона").font(.headline)
            Chart(counts) { bucket in
                BarMark(x: .value("Часы", bucket.label),
                        y: .value("Замеров", bucket.below))
                    .foregroundStyle(by: .value("Категория", "Ниже"))
                    .position(by: .value("Категория", "Ниже"))
                    .cornerRadius(3)
                BarMark(x: .value("Часы", bucket.label),
                        y: .value("Замеров", bucket.above))
                    .foregroundStyle(by: .value("Категория", "Выше"))
                    .position(by: .value("Категория", "Выше"))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale(["Ниже": Color.red, "Выше": Color.orange])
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
            InfoNote(text: "Приложение не рассчитывает дозы инсулина и не заменяет согласованный с врачом план лечения.")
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

private struct DailyGlucoseChart: View {
    let entries: [DiaryEntry]
    let date: Date
    let low: Double
    let high: Double
    private var start: Date { Calendar.current.startOfDay(for: date) }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: start)! }
    private var upper: Double {
        max(high + 2, (entries.compactMap(\.glucose).max() ?? high) + 2)
    }

    var body: some View {
        Chart {
            RectangleMark(xStart: .value("Начало", start), xEnd: .value("Конец", end),
                          yStart: .value("Нижняя граница", low),
                          yEnd: .value("Верхняя граница", high))
                .foregroundStyle(Color.green.opacity(0.10))
            RuleMark(y: .value("Нижняя граница", low))
                .foregroundStyle(Color.green.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            RuleMark(y: .value("Верхняя граница", high))
                .foregroundStyle(Color.green.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            ForEach(entries) { entry in
                if let glucose = entry.glucose {
                    PointMark(x: .value("Время", entry.date),
                              y: .value("Глюкоза", glucose))
                        .foregroundStyle(Theme.glucoseColor(glucose, low: low, high: high))
                        .symbolSize(65)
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
