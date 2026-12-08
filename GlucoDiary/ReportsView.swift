import SwiftUI
import Charts

private enum ReportKind: String, CaseIterable, Identifiable {
    case daily, profile, range, average, outside, a1c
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

@MainActor
struct ReportsView: View {
    @EnvironmentObject private var store: DiaryStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @AppStorage(GlucoseUnit.key) private var unit = GlucoseUnit.mmol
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
                    } else if measurements.isEmpty {
                        Panel {
                            Label("Нет замеров глюкозы", systemImage: "chart.xyaxis.line")
                                .font(.title3.bold())
                            Text("Выберите другую дату или добавьте показатель в дневнике. Пропуски не считаются нулём.")
                                .foregroundStyle(Theme.secondaryText)
                        }
                    } else {
                        reportContent
                        HStack(alignment: .top, spacing: 10) {
                            if report == .daily {
                                MetricTile(title: String(localized: "Средняя"),
                                           value: unit.display(DiaryStats.mean(entries), digits: 1),
                                           unit: unit.label)
                            }
                            MetricTile(title: String(localized: "Замеров"), value: String(measurements.count),
                                       unit: report == .daily ? String(localized: "за день") : String(localized: "за период"))
                            MetricTile(title: String(localized: "Дни"),
                                       value: String(localized: "\(DiaryStats.coverage(entries)) из \(selectedDays)"),
                                       unit: String(localized: "с замерами"))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        InfoNote(text: String(localized: "Отчёты описывают только введённые значения. Это не данные непрерывного мониторинга и не рекомендации по лечению."))
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .followsToday($date)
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
            Text("Глюкоза · \(unit.label)").font(.title3.bold())
            DailyGlucoseChart(entries: measurements, date: date, low: low, high: high)
            InfoNote(text: String(localized: "Каждая точка — отдельный ручной замер. Между точками нет данных. Зелёная область показывает диапазон из настроек."))
            DisclosureGroup("Значения и время") {
                ForEach(measurements) { entry in
                    HStack {
                        Text(entry.date, format: .dateTime.hour().minute())
                        Spacer()
                        Text("\(unit.display(entry.glucose)) \(unit.label)")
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
                RuleMark(x: .value(String(localized: "Часы"), bucket.label),
                         yStart: .value(String(localized: "Минимум"), unit.value(bucket.minimum ?? 0)),
                         yEnd: .value(String(localized: "Максимум"), unit.value(bucket.maximum ?? 0)))
                    .foregroundStyle(Theme.blue.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 10, lineCap: .round))
                PointMark(x: .value(String(localized: "Часы"), bucket.label),
                          y: .value(String(localized: "Средняя"), unit.value(bucket.mean ?? 0)))
                    .foregroundStyle(Theme.blue).symbolSize(55)
            }
            .chartXScale(domain: buckets.map(\.label))
            .chartYAxisLabel(unit.label)
            .frame(height: 280)
            .accessibilityHidden(true)
            InfoNote(text: String(localized: "Линия: минимум–максимум; точка: среднее в трёхчасовом интервале. Это профиль ручных замеров, не AGP и не процентили датчика."))
            bucketTable(showRange: true)
        }
    }

    private var averageReport: some View {
        Panel {
            Text("Среднее по времени суток").font(.title3.bold())
            Chart(buckets.filter { $0.mean != nil }) { bucket in
                BarMark(x: .value(String(localized: "Часы"), bucket.label),
                        y: .value(String(localized: "Средняя"), unit.value(bucket.mean ?? 0)))
                    .foregroundStyle(Theme.blue)
                    .cornerRadius(4)
            }
            .chartXScale(domain: buckets.map(\.label))
            .chartYAxisLabel(unit.label)
            .frame(height: 280)
            .accessibilityHidden(true)
            InfoNote(text: String(localized: "Среднее арифметическое ручных замеров в каждом трёхчасовом интервале. Отсутствующие значения не включены."))
            bucketTable(showRange: false)
        }
    }

    private var rangeReport: some View {
        let counts = DiaryStats.distribution(entries, low: low, high: high)
        let colors = [Theme.red, Theme.green, Theme.orange]
        let total = counts.first?.total ?? 0
        return Panel {
            Text("Замеры в диапазоне").font(.title3.bold())
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(NumberInput.display(counts[1].percent, digits: 0)) %")
                    .font(Theme.number(56)).monospacedDigit()
                Text("из \(total) замеров")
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
                        Text(item.id == 1 ? String(localized: "В диапазоне") : item.label)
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
            InfoNote(text: String(localized: "Это доля замеров, а не время в диапазоне (TIR). Каждое измерение имеет одинаковый вес. Границы диапазона (\(unit.display(low, digits: 1))–\(unit.display(high, digits: 1)) \(unit.label)) включены в среднюю категорию."))
        }
    }

    private var outsideReport: some View {
        let counts = DiaryStats.outsideRange(measurements, low: low, high: high)
        let below = counts.reduce(0) { $0 + $1.below }
        let above = counts.reduce(0) { $0 + $1.above }
        return Panel {
            Text("Ниже и выше диапазона").font(.title3.bold())
            Chart(counts) { bucket in
                BarMark(x: .value(String(localized: "Часы"), bucket.label),
                        y: .value(String(localized: "Замеров"), bucket.below))
                    .foregroundStyle(by: .value(String(localized: "Категория"), String(localized: "Ниже")))
                    .position(by: .value(String(localized: "Категория"), String(localized: "Ниже")))
                    .cornerRadius(3)
                BarMark(x: .value(String(localized: "Часы"), bucket.label),
                        y: .value(String(localized: "Замеров"), bucket.above))
                    .foregroundStyle(by: .value(String(localized: "Категория"), String(localized: "Выше")))
                    .position(by: .value(String(localized: "Категория"), String(localized: "Выше")))
                    .cornerRadius(3)
            }
            .chartForegroundStyleScale([String(localized: "Ниже"): Theme.red, String(localized: "Выше"): Theme.orange])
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
            Text("Ниже \(unit.display(low, digits: 1)) \(unit.label): \(below)")
                .font(.subheadline)
            Text("Выше \(unit.display(high, digits: 1)) \(unit.label): \(above)")
                .font(.subheadline)
            InfoNote(text: String(localized: "«Вне нормы» здесь означает вне диапазона из настроек, а не медицинский диагноз. Подсчитываются отдельные замеры, не клинические эпизоды. Значения ровно на границах не включаются."))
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
            InfoNote(text: String(localized: "Приложение не рассчитывает дозы инсулина и не заменяет согласованный с врачом план лечения."))
        }
    }

    private func bucketTable(showRange: Bool) -> some View {
        DisclosureGroup("Таблица значений") {
            ForEach(buckets) { bucket in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(bucket.label)
                        Spacer()
                        Text("\(unit.display(bucket.mean, digits: 2)) \(unit.label)")
                    }
                    Text(showRange && !bucket.values.isEmpty
                         ? String(localized: "Мин. \(unit.display(bucket.minimum)), макс. \(unit.display(bucket.maximum)) · \(bucket.values.count) зам.")
                         : String(localized: "\(bucket.values.count) зам."))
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
    @AppStorage(GlucoseUnit.key) private var unit = GlucoseUnit.mmol
    private var start: Date { Calendar.current.startOfDay(for: date) }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: start)! }
    private var upper: Double {
        unit.value(max(high + 2, (entries.compactMap(\.glucose).max() ?? high) + 2))
    }

    var body: some View {
        Chart {
            RectangleMark(xStart: .value(String(localized: "Начало"), start), xEnd: .value(String(localized: "Конец"), end),
                          yStart: .value(String(localized: "Нижняя граница"), unit.value(low)),
                          yEnd: .value(String(localized: "Верхняя граница"), unit.value(high)))
                .foregroundStyle(Theme.greenTint)
            RuleMark(y: .value(String(localized: "Нижняя граница"), unit.value(low)))
                .foregroundStyle(Theme.green.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            RuleMark(y: .value(String(localized: "Верхняя граница"), unit.value(high)))
                .foregroundStyle(Theme.green.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            ForEach(entries) { entry in
                if let glucose = entry.glucose {
                    PointMark(x: .value(String(localized: "Время"), entry.date),
                              y: .value(String(localized: "Глюкоза"), unit.value(glucose)))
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
