import SwiftUI

@MainActor
struct RootView: View {
    @EnvironmentObject private var store: DiaryStore
    var body: some View {
        Group {
            if let error = store.loadError {
                ContentUnavailableView {
                    Label("Дневник не загружен", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(error + "\nДанные не будут перезаписаны.")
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
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var date = Date.now
    @State private var showNewEntry = false
    @State private var editing: DiaryEntry?

    private var entries: [DiaryEntry] {
        DiaryStats.entries(store.entries, ending: date, days: 1)
    }
    private func total(_ keyPath: KeyPath<DiaryEntry, Double?>) -> String {
        let values = entries.compactMap { $0[keyPath: keyPath] }
        return values.isEmpty ? "—" : NumberInput.display(values.reduce(0, +))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DaySelector(date: $date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        SensorCurrentPanel()
                        DiaryActivityPanel(entries: store.entries)
                        Panel {
                            HStack {
                                Text("Итоги дня").font(.headline)
                                Spacer()
                                Text("\(entries.count) зап.").font(.caption).foregroundStyle(.secondary)
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: 14) { summaryMetrics }
                                VStack(alignment: .leading, spacing: 18) { summaryMetrics }
                            }
                            Text("ХЕ: среднее за приём пищи. Один приём = одна запись с ХЕ больше нуля. Инсулин: сумма за день.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        MedicationChecklist(date: date)
                        HStack {
                            Text("Последние записи").font(.headline)
                            Spacer()
                            if !Calendar.current.isDateInToday(date) {
                                Button("Сегодня") { date = .now }.font(.subheadline)
                            }
                        }
                        if store.entries.isEmpty {
                            ContentUnavailableView(
                                "Пока нет записей",
                                systemImage: "square.and.pencil",
                                description: Text("Добавьте глюкозу, съеденные ХЕ или уже введённый инсулин.")
                            )
                        } else {
                            Panel {
                                ForEach(Array(store.entries.prefix(4))) { entry in
                                    if entry.id != store.entries.first?.id { Divider() }
                                    Button { editing = entry } label: {
                                        DiaryEntryRow(entry: entry, low: low, high: high, showDate: true)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Открыть для редактирования")
                                }
                                Text("Показано \(min(4, store.entries.count)) из \(store.entries.count) · за все даты")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        NavigationLink {
                            EntryHistoryView()
                        } label: {
                            HStack {
                                Text("Показать все записи (\(store.entries.count))")
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("diary.allEntries")
                    }
                    .padding(16)
                }
                .background(Theme.background)
            }
            .navigationTitle("Дневник")
            .followsToday($date)
            .safeAreaInset(edge: .bottom) {
                Button { showNewEntry = true } label: {
                    Label("Быстрая запись", systemImage: "plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("diary.quickEntry")
                .controlSize(.large)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.regularMaterial)
            }
            .sheet(isPresented: $showNewEntry) {
                EntryEditor(initialDate: initialEntryDate)
            }
            .sheet(item: $editing) { entry in
                EntryEditor(existing: entry, initialDate: entry.date)
            }
        }
    }

    private var initialEntryDate: Date {
        if Calendar.current.isDateInToday(date) { return .now }
        let time = Calendar.current.dateComponents([.hour, .minute], from: .now)
        return Calendar.current.date(bySettingHour: time.hour ?? 12,
                                     minute: time.minute ?? 0, second: 0, of: date) ?? date
    }

    @ViewBuilder private var summaryMetrics: some View {
        MetricValue(title: "Средняя глюкоза",
                    value: NumberInput.display(DiaryStats.mean(entries), digits: 2), unit: "ммоль/л")
        MetricValue(title: "Средние ХЕ",
                    value: NumberInput.display(DiaryStats.meanBreadUnits(entries), digits: 2),
                    unit: "ХЕ / приём")
        MetricValue(title: "Введено", value: total(\.insulin), unit: "ед. инсулина")
    }

}

private struct DiaryActivityPanel: View {
    let entries: [DiaryEntry]

    var body: some View {
        // Recomputed from persisted timestamps, so backgrounding/relaunch does
        // not reset the counter. No background timer or notification permission.
        // The streak scans every entry, so it refreshes once a minute (and on
        // any change to entries); only the elapsed-time text ticks every second.
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            let streak = DiaryStats.streak(entries, now: now)
            let latest = DiaryStats.latestDate(entries, now: now)
            let hasEntryToday = entries.contains {
                $0.date <= now && Calendar.current.isDate($0.date, inSameDayAs: now)
            }
            Panel {
                HStack {
                    Label("Дней подряд: \(streak)", systemImage: "calendar.badge.checkmark")
                        .font(.headline)
                    Spacer()
                }
                if let latest {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("С последней записи").font(.caption).foregroundStyle(.secondary)
                        TimelineView(.periodic(from: .now, by: 1)) { second in
                            Text(DiaryStats.elapsed(since: latest, now: second.date))
                                .font(.title2.weight(.semibold)).monospacedDigit()
                                .contentTransition(.identity)
                        }
                        Text(latest, format: .dateTime.day().month().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Добавьте первую запись, чтобы начать отсчёт.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if streak > 0, !hasEntryToday {
                    Text("Сегодня ещё нет записи. Серия сохранится, если добавить её до конца дня.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DiaryEntryRow: View {
    let entry: DiaryEntry
    let low: Double
    let high: Double
    var showDate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if showDate {
                    Text(entry.date, format: .dateTime.day().month().hour().minute())
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                } else {
                    Text(entry.date, format: .dateTime.hour().minute())
                        .font(.headline).monospacedDigit()
                }
                Spacer()
                Text(entry.context.title).font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { metrics }
                VStack(alignment: .leading, spacing: 8) { metrics }
            }
            if let glucose = entry.glucose {
                Label(Theme.glucoseLabel(glucose, low: low, high: high),
                      systemImage: glucose < low ? "arrow.down.circle" :
                        glucose > high ? "arrow.up.circle" : "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
            if entry.insulin != nil {
                Text(entry.insulinKind.title).font(.caption).foregroundStyle(.secondary)
                if let calculation = entry.calculation {
                    Text("Расчёт: \(calculation.formula)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !entry.note.isEmpty {
                Text(entry.note).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var metrics: some View {
        if let glucose = entry.glucose {
            HStack(spacing: 4) {
                Text("\(NumberInput.display(glucose)) ммоль/л").font(.subheadline.weight(.medium))
                if entry.glucoseOrigin == .sensor {
                    Image(systemName: "sensor.tag.radiowaves.forward").font(.caption)
                        .foregroundStyle(Theme.sensor)
                        .accessibilityLabel("с сенсора")
                }
            }
        }
        if let carbs = entry.breadUnits {
            Text("\(NumberInput.display(carbs)) ХЕ").font(.subheadline)
        }
        if let insulin = entry.insulin {
            Text("\(NumberInput.display(insulin)) ед.").font(.subheadline)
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
