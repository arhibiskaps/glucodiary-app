import SwiftUI

enum SensorSettings {
    /// New diary entries take the current sensor value as "Глюкоза".
    static let autofillKey = "sensorAutofillGlucose"
}

enum SensorTexts {
    static let unverified = String(localized: "Значения сенсора не проверены. Перед любым решением о лечении сверьте их с глюкометром.")

    static func state(_ state: SensorConnectionState) -> String {
        switch state {
        case .notPaired: String(localized: "Не подключён")
        case .scanningNFC: String(localized: "Сканирование NFC…")
        case .searching: String(localized: "Поиск сенсора по Bluetooth…")
        case .connecting: String(localized: "Подключение…")
        case .connected: String(localized: "Подключён")
        case .connectedNoValue: String(localized: "На связи, без значения")
        case .waiting(let message): message
        case .failed(let message): message
        }
    }

    static func minutesAgo(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        switch minutes {
        case 0: return String(localized: "только что")
        case ..<60: return String(localized: "\(minutes) мин назад")
        case ..<1440: return String(localized: "\(minutes / 60) ч \(minutes % 60) мин назад")
        default: return String(localized: "\(minutes / 1440) дн. назад")
        }
    }

    static let noValue = String(localized: "Сенсор на связи, но сейчас не передаёт значение. Обычно показания возвращаются сами через несколько минут.")

    static func historyResult(_ result: SensorManager.HistoryResult) -> String {
        switch result {
        case .added(let count): String(localized: "Пропуски заполнены: добавлено показаний — \(count).")
        case .nothingNew: String(localized: "Новых показаний нет: всё, что хранит сенсор, уже сохранено.")
        case .failed(let message): message
        }
    }

    static func remaining(until end: Date, now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "срок истёк") }
        let hours = Int(seconds / 3600)
        return hours >= 24 ? String(localized: "\(hours / 24) дн. \(hours % 24) ч") : String(localized: "\(hours) ч \(Int(seconds / 60) % 60) мин")
    }
}

/// Current sensor value on the diary screen.
@MainActor
struct SensorCurrentPanel: View {
    @EnvironmentObject private var sensor: SensorManager
    @EnvironmentObject private var readings: SensorReadingStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @State private var historyResult: SensorManager.HistoryResult?

    var body: some View {
        if sensor.info != nil || readings.latest != nil {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                panel(now: context.date)
            }
        }
    }

    private func panel(now: Date) -> some View {
        let latest = readings.latest
        let stale = SensorStats.isStale(latest, now: now)
        let recent = latest.map { readings.readings(from: $0.date.addingTimeInterval(-16 * 60),
                                                    to: $0.date.addingTimeInterval(1)) } ?? []
        let trend = SensorStats.trend(recent, now: now)
        return Panel {
            HStack(spacing: 8) {
                Label("Сенсор", systemImage: "sensor.tag.radiowaves.forward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.sensorText)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.sensorTint, in: Capsule())
                Spacer(minLength: 0)
                Text(SensorTexts.state(sensor.state))
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if let latest {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(SensorStats.display(latest))
                        .font(Theme.number(68)).monospacedDigit()
                        .foregroundStyle(stale ? Theme.secondaryText : Color.primary)
                        .strikethrough(stale)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("ммоль/л").font(.title3).foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 0)
                    if let trend, !stale {
                        Text(trend.arrow)
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.sensorText)
                            .accessibilityLabel(trend.title)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sensor.current")
                if stale {
                    Label("Данные устарели: последнее значение \(SensorTexts.minutesAgo(latest.date, now: now)) (\(latest.date.formatted(date: .omitted, time: .shortened))).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.body.weight(.semibold)).foregroundStyle(Theme.orangeText)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { readingFooter(latest, trend: trend, now: now) }
                        VStack(alignment: .leading, spacing: 8) { readingFooter(latest, trend: trend, now: now) }
                    }
                }
            } else {
                Text("Показаний пока нет.").font(Theme.number(34))
            }
            if sensor.state == .connectedNoValue {
                Label(SensorTexts.noValue, systemImage: "hourglass")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            gapFill(now: now, stale: stale)
            InfoNote(verbatim: SensorTexts.unverified)
        }
    }

    @ViewBuilder
    private func readingFooter(_ latest: SensorReading, trend: SensorStats.Trend?, now: Date) -> some View {
        RangeChip(value: latest.mmol, low: low, high: high)
        Text("\(SensorTexts.minutesAgo(latest.date, now: now)) · \(latest.date.formatted(date: .omitted, time: .shortened))\(trend.map { " · \($0.title)" } ?? "")")
            .font(.body).foregroundStyle(Theme.secondaryText)
    }

    /// Offers an NFC read of the sensor's memory when data is missing that the
    /// sensor still keeps (about the last 8 hours).
    @ViewBuilder
    private func gapFill(now: Date, stale: Bool) -> some View {
        if let serial = sensor.info?.serial, sensor.canReadStoredHistory {
            let window = now.addingTimeInterval(-SensorStats.sensorHistoryWindow)
            let gap = SensorStats.gaps(readings.readings(from: window, to: now.addingTimeInterval(1)),
                                       serial: serial, since: window).last
            if stale || gap != nil || historyResult != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let gap, !stale {
                        Text("Пропуск в данных: \(gap.start.formatted(date: .omitted, time: .shortened))–\(gap.end.formatted(date: .omitted, time: .shortened)).")
                            .font(.subheadline)
                    }
                    if stale || gap != nil {
                        Button {
                            Task { historyResult = await sensor.readStoredHistory() }
                        } label: {
                            Label("Заполнить пропуск (NFC)", systemImage: "wave.3.right")
                        }
                        .buttonStyle(.plain)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.sensorText)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Theme.sensorTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .disabled(sensor.isReadingHistory)
                        .accessibilityIdentifier("sensor.fillGaps")
                    }
                    if let historyResult {
                        Text(SensorTexts.historyResult(historyResult)).font(.footnote)
                            .foregroundStyle(historyResult.isFailure ? Theme.redText : Theme.secondaryText)
                    }
                }
            }
        }
    }
}

extension SensorManager.HistoryResult {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// "Сенсор" section in Settings.
@MainActor
struct SensorSettingsSection: View {
    @EnvironmentObject private var sensor: SensorManager
    @EnvironmentObject private var readings: SensorReadingStore
    @AppStorage(SensorSettings.autofillKey) private var autofill = true
    @State private var confirmDisconnect = false
    @State private var confirmReplace = false
    @State private var historyResult: SensorManager.HistoryResult?

    var body: some View {
        Section {
            Label(SensorTexts.unverified, systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(.orange)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                details(now: context.date)
            }
            if sensor.info != nil, sensor.canReadStoredHistory {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Заполнить пропуски (NFC)", systemImage: "clock.arrow.circlepath") {
                        Task { historyResult = await sensor.readStoredHistory() }
                    }
                    .disabled(sensor.isReadingHistory)
                    Text("Сенсор хранит последние 8 часов (значение каждые 15 минут) и последние 16 минут поминутно. Сканирование только читает память сенсора и не меняет подключение по Bluetooth.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let historyResult {
                        Text(SensorTexts.historyResult(historyResult)).font(.footnote)
                            .foregroundStyle(historyResult.isFailure ? Color.red : Color.secondary)
                    }
                }
            }
            if let info = sensor.info {
                Button("Подключить другой сенсор", systemImage: "wave.3.right") { confirmReplace = true }
                    .disabled(sensor.state == .scanningNFC)
                    .confirmationDialog("Подключить другой сенсор?", isPresented: $confirmReplace,
                                        titleVisibility: .visible) {
                        Button("Сканировать") { sensor.connect() }
                    } message: {
                        Text("Текущий сенсор будет отключён после успешного сканирования нового.")
                    }
                Button("Отключить сенсор", systemImage: "xmark.circle", role: .destructive) { confirmDisconnect = true }
                    .confirmationDialog("Отключить сенсор \(info.serial)?", isPresented: $confirmDisconnect,
                                        titleVisibility: .visible) {
                        Button("Отключить", role: .destructive) { sensor.disconnect() }
                    } message: {
                        Text("GlucoDiary перестанет получать показания. Сохранённые показания останутся. Чтобы подключить сенсор снова, его нужно будет снова отсканировать.")
                    }
            } else {
                Button {
                    sensor.connect()
                } label: {
                    Label("Подключить сенсор", systemImage: "wave.3.right").font(.headline)
                }
                .disabled(sensor.state == .scanningNFC)
                .accessibilityIdentifier("sensor.connect")
            }
            Toggle("Подставлять глюкозу с сенсора", isOn: $autofill)
        } header: { Text("Сенсор") } footer: {
            Text("FreeStyle Libre 2 Plus (EU), напрямую по Bluetooth, без интернета. Перед подключением выключите Bluetooth для приложения Abbott: Настройки iOS → приложение FreeStyle Libre / LibreLink → Bluetooth. После подключения к GlucoDiary приложение Abbott не получает данные и не подаёт тревоги с этого сенсора, пока вы снова не отсканируете сенсор в нём. «Подставлять глюкозу»: новая запись получает последнее значение сенсора не старше 5 минут; его можно изменить.")
        }
    }

    @ViewBuilder
    private func details(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Состояние") {
                Text(SensorTexts.state(sensor.state))
                    .foregroundStyle(isFailure ? Color.red : Color.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("sensor.state")
            if let info = sensor.info {
                LabeledContent("Серийный номер", value: info.serial)
                LabeledContent("Тип", value: info.typeDescription)
                if let start = info.startDate {
                    LabeledContent("Начало работы", value: start.formatted(date: .abbreviated, time: .shortened))
                }
                if let end = info.endDate {
                    LabeledContent("Осталось", value: SensorTexts.remaining(until: end, now: now))
                }
                if let latest = readings.latest, latest.serial == info.serial {
                    LabeledContent("Последнее показание", value: SensorTexts.minutesAgo(latest.date, now: now))
                }
                if let share = SensorStats.receivedShare(
                    readings.readings(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(1)),
                    serial: info.serial, since: info.pairedAt, now: now) {
                    LabeledContent("Получено за 24 ч",
                                   value: String(localized: "\(share.received) из \(share.expected) мин (\(Int((Double(share.received) / Double(share.expected) * 100).rounded())) %)"))
                }
            }
            if let error = readings.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        .font(.subheadline)
    }

    private var isFailure: Bool {
        if case .failed = sensor.state { return true }
        return false
    }
}

/// "Тревоги сенсора" section in Settings. Everything is off by default.
@MainActor
struct SensorAlarmSection: View {
    private typealias Key = SensorAlarmSettings.Key
    @EnvironmentObject private var alarms: SensorAlarmManager
    @Environment(\.openURL) private var openURL
    @AppStorage(Key.lowEnabled) private var lowEnabled = false
    @AppStorage(Key.highEnabled) private var highEnabled = false
    @AppStorage(RangeSettings.lowKey) private var lowMmol = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var highMmol = RangeSettings.defaultHigh
    @AppStorage(Key.signalLossEnabled) private var signalLossEnabled = false
    @AppStorage(Key.signalLossMinutes) private var signalLossMinutes = SensorAlarmSettings.defaultSignalLossMinutes
    @AppStorage(Key.repeatMinutes) private var repeatMinutes = SensorAlarmSettings.defaultRepeatMinutes

    private var signature: String {
        "\(lowEnabled)\(lowMmol)\(highEnabled)\(highMmol)\(signalLossEnabled)\(signalLossMinutes)\(repeatMinutes)"
    }

    var body: some View {
        Section {
            Toggle("Низкая глюкоза", isOn: $lowEnabled)
                .accessibilityIdentifier("alarm.low")
            if lowEnabled {
                LabeledContent("Ниже", value: String(localized: "\(NumberInput.display(lowMmol, digits: 1)) ммоль/л"))
            }
            Toggle("Высокая глюкоза", isOn: $highEnabled)
                .accessibilityIdentifier("alarm.high")
            if highEnabled {
                LabeledContent("Выше", value: String(localized: "\(NumberInput.display(highMmol, digits: 1)) ммоль/л"))
            }
            if lowEnabled || highEnabled {
                Picker("Повтор", selection: $repeatMinutes) {
                    ForEach(SensorAlarmSettings.repeatChoices, id: \.self) { minutes in
                        Text(minutes == 0 ? "Не повторять" : "Каждые \(minutes) мин").tag(minutes)
                    }
                }
            }
            Toggle("Потеря сигнала", isOn: $signalLossEnabled)
                .accessibilityIdentifier("alarm.signalLoss")
            if signalLossEnabled {
                Picker("Нет показаний дольше", selection: $signalLossMinutes) {
                    ForEach(SensorAlarmSettings.signalLossChoices, id: \.self) { Text("\($0) мин").tag($0) }
                }
                if let due = alarms.signalLossDue {
                    Text("Сработает в \(due.formatted(date: .omitted, time: .shortened)), если до этого не придёт новое показание.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if lowEnabled || highEnabled || signalLossEnabled {
                if alarms.authorization == .denied {
                    Label("Уведомления запрещены в настройках iOS — тревоги не будут показаны.",
                          systemImage: "bell.slash.fill")
                        .font(.subheadline).foregroundStyle(.red)
                    Button("Открыть настройки iOS") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            if let error = alarms.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: { Text("Тревоги сенсора") } footer: {
            Text("""
            Пороги — ваш «Диапазон глюкозы» (раздел «Отображение отчётов»); значение на самой границе тревогу не вызывает. Тревоги сравнивают непроверенные значения сенсора с этим диапазоном. Это не рекомендации по лечению: проверьте глюкометром.

            Это обычные локальные уведомления. В беззвучном режиме звука нет. В режиме «Фокус» они пройдут, если для GlucoDiary разрешены срочные уведомления. Критические оповещения (звук даже в беззвучном режиме) требуют отдельного разрешения Apple и не реализованы.

            Низкая и высокая глюкоза проверяются только по свежим показаниям, пока iPhone получает их по Bluetooth. Если приложение закрыто смахиванием, iPhone далеко или выключен Bluetooth, придёт только тревога потери сигнала. Тревоги приложения Abbott с подключённым к GlucoDiary сенсором не работают.
            """)
        }
        .onAppear { alarms.refreshAuthorization() }
        .onChange(of: signature) { _, _ in alarms.settingsChanged() }
    }
}
