import SwiftUI

extension Theme {
    /// Sensor data is always drawn in this colour, so it is never mistaken
    /// for a manual measurement.
    static let sensor = Color.purple
}

enum SensorSettings {
    /// New diary entries take the current sensor value as "Глюкоза".
    static let autofillKey = "sensorAutofillGlucose"
}

enum SensorTexts {
    static let unverified = "Значения сенсора не проверены. Перед любым решением о лечении сверьте их с глюкометром."

    static func state(_ state: SensorConnectionState) -> String {
        switch state {
        case .notPaired: "Не подключён"
        case .scanningNFC: "Сканирование NFC…"
        case .searching: "Поиск сенсора по Bluetooth…"
        case .connecting: "Подключение…"
        case .connected: "Подключён"
        case .waiting(let message): message
        case .failed(let message): message
        }
    }

    static func minutesAgo(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        switch minutes {
        case 0: return "только что"
        case ..<60: return "\(minutes) мин назад"
        case ..<1440: return "\(minutes / 60) ч \(minutes % 60) мин назад"
        default: return "\(minutes / 1440) дн. назад"
        }
    }

    static func remaining(until end: Date, now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return "срок истёк" }
        let hours = Int(seconds / 3600)
        return hours >= 24 ? "\(hours / 24) дн. \(hours % 24) ч" : "\(hours) ч \(Int(seconds / 60) % 60) мин"
    }
}

/// Current sensor value on the diary screen.
@MainActor
struct SensorCurrentPanel: View {
    @EnvironmentObject private var sensor: SensorManager
    @EnvironmentObject private var readings: SensorReadingStore
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh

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
            HStack {
                Label("Сенсор", systemImage: "sensor.tag.radiowaves.forward")
                    .font(.headline).foregroundStyle(Theme.sensor)
                Spacer()
                Text(SensorTexts.state(sensor.state))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let latest {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(SensorStats.display(latest))
                        .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(stale ? Color.secondary : Theme.glucoseColor(latest.mmol, low: low, high: high))
                        .strikethrough(stale)
                    Text("ммоль/л").foregroundStyle(.secondary)
                    if let trend {
                        Text(trend.arrow).font(.system(size: 34, weight: .semibold))
                            .accessibilityLabel(trend.title)
                    }
                    Spacer()
                }
                .accessibilityIdentifier("sensor.current")
                if stale {
                    Label("Данные устарели: последнее значение \(SensorTexts.minutesAgo(latest.date, now: now)) (\(latest.date.formatted(date: .omitted, time: .shortened))).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                } else {
                    Text("\(SensorTexts.minutesAgo(latest.date, now: now)) · \(latest.date.formatted(date: .omitted, time: .shortened))\(trend.map { " · \($0.title)" } ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Text("Показаний пока нет.").foregroundStyle(.secondary)
            }
            InfoNote(text: SensorTexts.unverified)
        }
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

    var body: some View {
        Section {
            Label(SensorTexts.unverified, systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(.orange)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                details(now: context.date)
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
                                   value: "\(share.received) из \(share.expected) мин (\(Int((Double(share.received) / Double(share.expected) * 100).rounded())) %)")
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
    @AppStorage(Key.lowMmol) private var lowMmol = SensorAlarmSettings.defaultLow
    @AppStorage(Key.highEnabled) private var highEnabled = false
    @AppStorage(Key.highMmol) private var highMmol = SensorAlarmSettings.defaultHigh
    @AppStorage(Key.signalLossEnabled) private var signalLossEnabled = false
    @AppStorage(Key.signalLossMinutes) private var signalLossMinutes = SensorAlarmSettings.defaultSignalLossMinutes
    @AppStorage(Key.repeatMinutes) private var repeatMinutes = SensorAlarmSettings.defaultRepeatMinutes

    private var signature: String {
        "\(lowEnabled)\(lowMmol)\(highEnabled)\(highMmol)\(signalLossEnabled)\(signalLossMinutes)\(repeatMinutes)"
    }

    /// Stepper on tenths, without floating-point drift (3,9 + 0,1 = 4,0).
    private func tenths(_ value: Binding<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 * 10).rounded() / 10 })
    }

    var body: some View {
        Section {
            Toggle("Низкая глюкоза", isOn: $lowEnabled)
                .accessibilityIdentifier("alarm.low")
            if lowEnabled {
                Stepper(value: tenths($lowMmol), in: SensorAlarmSettings.lowRange, step: 0.1) {
                    LabeledContent("Порог: не выше", value: "\(NumberInput.display(lowMmol, digits: 1)) ммоль/л")
                }
            }
            Toggle("Высокая глюкоза", isOn: $highEnabled)
                .accessibilityIdentifier("alarm.high")
            if highEnabled {
                Stepper(value: tenths($highMmol), in: SensorAlarmSettings.highRange, step: 0.1) {
                    LabeledContent("Порог: не ниже", value: "\(NumberInput.display(highMmol, digits: 1)) ммоль/л")
                }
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
            Тревоги сравнивают непроверенные значения сенсора с вашими порогами. Это не рекомендации по лечению: проверьте глюкометром.

            Это обычные локальные уведомления. В беззвучном режиме звука нет. В режиме «Фокус» они пройдут, если для GlucoDiary разрешены срочные уведомления. Критические оповещения (звук даже в беззвучном режиме) требуют отдельного разрешения Apple и не реализованы.

            Низкая и высокая глюкоза проверяются только по свежим показаниям, пока iPhone получает их по Bluetooth. Если приложение закрыто смахиванием, iPhone далеко или выключен Bluetooth, придёт только тревога потери сигнала. Тревоги приложения Abbott с подключённым к GlucoDiary сенсором не работают.
            """)
        }
        .onAppear { alarms.refreshAuthorization() }
        .onChange(of: signature) { _, _ in alarms.settingsChanged() }
    }
}
