import WidgetKit
import SwiftUI
import AppIntents

@main
struct GlucoDiaryWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        PillsWidget()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    static let sample = WidgetSnapshot(
        locked: false, mgdl: false, grams: false, low: 3.9, high: 10.0,
        lastGlucose: 6.8, lastGlucoseDate: .now.addingTimeInterval(-2_700),
        dayKey: WidgetShared.dayKey(for: .now), todayAverage: 7.2, todayReadings: 3, todayCarbs: 3.5,
        pills: [.init(slot: "daytime", title: String(localized: "Днём"), takenAt: .now.addingTimeInterval(-9_000)),
                .init(slot: "bedtime", title: String(localized: "Перед сном"), takenAt: nil)])

    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let snapshot = context.isPreview ? Self.sample : (WidgetSnapshot.load() ?? .empty)
        completion(SnapshotEntry(date: .now, snapshot: snapshot.asOf(.now)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date.now
        let snapshot = WidgetSnapshot.load() ?? .empty
        let midnight = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 60)
        // At midnight the "today" values and pill marks start over.
        completion(Timeline(entries: [SnapshotEntry(date: now, snapshot: snapshot.asOf(now)),
                                      SnapshotEntry(date: midnight, snapshot: snapshot.asOf(midnight))],
                            policy: .atEnd))
    }
}

// MARK: - Look

enum WTheme {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }
    static let background = dynamic(0xFFFFFF, 0x1E1E1E)
    static let secondaryText = dynamic(0x5F5B55, 0xADADAD)
    static let blue = dynamic(0x0A66C2, 0x5AA5F2)
    static let blueTint = dynamic(0xE7F0FA, 0x1B2A3B)
    static let green = dynamic(0x2E8540, 0x5BC46B)
    static let greenTint = dynamic(0xE6F2E7, 0x1C2E1F)
    static let greenText = dynamic(0x1E6B2A, 0x93DC9D)
    static let orange = dynamic(0xC2410C, 0xF08A4B)
    static let red = dynamic(0xC62828, 0xF07070)
    static let buttonBorder = dynamic(0xD9D3C9, 0x3A3A3A)

    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }

    static func glucoseColor(_ mmol: Double, _ s: WidgetSnapshot) -> Color {
        // Same rule as the app: in mg/dL compare the whole numbers shown.
        func shown(_ v: Double) -> Double { s.mgdl ? (v * 18.016).rounded() : v }
        return shown(mmol) < shown(s.low) ? red : shown(mmol) > shown(s.high) ? orange : green
    }
}

extension WidgetSnapshot {
    var unitLabel: String { mgdl ? String(localized: "мг/дл") : String(localized: "ммоль/л") }
    var carbLabel: String { grams ? String(localized: "г") : String(localized: "ХЕ") }

    func glucose(_ mmol: Double) -> String {
        mgdl ? (mmol * 18.016).formatted(.number.precision(.fractionLength(0)))
             : mmol.formatted(.number.precision(.fractionLength(0...1)))
    }

    var averageText: String? { todayAverage.map { "Ø " + glucose($0) } }
    var carbsText: String? {
        todayCarbs.map { $0.formatted(.number.precision(.fractionLength(0...1))) + " " + carbLabel }
    }
    var weekLine: String? { weekAverage.map { String(localized: "7 дн. Ø \(glucose($0))") } }
    var todayLine: String? {
        let parts = [averageText, carbsText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Today widget

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GlucoDiaryToday", provider: SnapshotProvider()) { entry in
            TodayView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { WTheme.background }
        }
        .configurationDisplayName("Последний замер")
        .description("Последний замер и итоги дня. Нажмите, чтобы добавить запись.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct TodayView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: inline
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            default: small
            }
        }
        .widgetURL(snapshot.locked ? WidgetShared.diaryURL : WidgetShared.newEntryURL)
    }

    @ViewBuilder private var inline: some View {
        if snapshot.locked {
            Label("Дневник закрыт", systemImage: "lock.fill")
        } else if let line = snapshot.todayLine {
            Label { Text(line).privacySensitive(!snapshot.showWhenLocked) } icon: { Image(systemName: "drop.fill") }
        } else {
            Label("Сегодня нет записей", systemImage: "drop")
        }
    }

    @ViewBuilder private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if snapshot.locked {
                Image(systemName: "lock.fill").font(.title3)
            } else if let value = snapshot.lastGlucose {
                VStack(spacing: 0) {
                    Text(snapshot.glucose(value))
                        .font(WTheme.number(20)).minimumScaleFactor(0.6).lineLimit(1)
                        .privacySensitive(!snapshot.showWhenLocked)
                    Text(snapshot.unitLabel).font(.system(size: 9, weight: .medium)).lineLimit(1)
                }
                .padding(4)
            } else {
                Image(systemName: "plus").font(.title2.weight(.semibold))
            }
        }
        .accessibilityLabel(Text("Новая запись"))
    }

    @ViewBuilder private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("GlucoDiary", systemImage: snapshot.locked ? "lock.fill" : "drop.fill")
                .font(.caption2.weight(.semibold))
            if snapshot.locked {
                Text("Дневник закрыт").font(.headline)
                Text("Нажмите, чтобы открыть").font(.caption)
            } else if let value = snapshot.lastGlucose {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(snapshot.glucose(value)).font(WTheme.number(22)).privacySensitive(!snapshot.showWhenLocked)
                    Text(snapshot.unitLabel).font(.caption)
                    if let date = snapshot.lastGlucoseDate {
                        Text(date, style: .time).font(.caption).privacySensitive(!snapshot.showWhenLocked)
                    }
                }
                Text(snapshot.todayLine ?? String(localized: "Сегодня нет записей"))
                    .font(.caption).lineLimit(1).privacySensitive(!snapshot.showWhenLocked)
            } else {
                Text("Нет замеров").font(.headline)
                Label("Новая запись", systemImage: "plus").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var small: some View {
        if snapshot.locked {
            LockedView()
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Последний замер").font(.caption.weight(.semibold))
                        .foregroundStyle(WTheme.secondaryText).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(WTheme.blue, in: Circle())
                        .accessibilityLabel(Text("Новая запись"))
                }
                Spacer(minLength: 0)
                if let value = snapshot.lastGlucose {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(snapshot.glucose(value))
                            .font(WTheme.number(40)).minimumScaleFactor(0.6).lineLimit(1)
                            .privacySensitive(!snapshot.showWhenLocked)
                        Circle().fill(WTheme.glucoseColor(value, snapshot)).frame(width: 9, height: 9)
                            .accessibilityHidden(true)
                            .privacySensitive(!snapshot.showWhenLocked)
                    }
                    HStack(spacing: 4) {
                        Text(snapshot.unitLabel)
                        if let date = snapshot.lastGlucoseDate {
                            Text("·")
                            Text(date, style: .time).privacySensitive(!snapshot.showWhenLocked)
                        }
                    }
                    .font(.caption).foregroundStyle(WTheme.secondaryText).lineLimit(1)
                } else {
                    Text("Нет замеров").font(.headline)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(snapshot.todayLine.map { String(localized: "Сегодня \($0)") }
                         ?? String(localized: "Сегодня нет записей"))
                    if let week = snapshot.weekLine { Text(week) }
                }
                .font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(WTheme.secondaryText)
                .privacySensitive(!snapshot.showWhenLocked)
            }
        }
    }
}

struct LockedView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill").font(.title2).foregroundStyle(WTheme.blue)
            Text("Дневник закрыт").font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            Text("Значения скрыты, пока включена блокировка.")
                .font(.caption2).foregroundStyle(WTheme.secondaryText).multilineTextAlignment(.center)
        }
        .widgetURL(WidgetShared.diaryURL)
    }
}

// MARK: - Pills widget

struct PillsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GlucoDiaryPills", provider: SnapshotProvider()) { entry in
            PillsView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { WTheme.background }
        }
        .configurationDisplayName("Таблетки")
        .description("Отметьте приём таблетки прямо с экрана «Домой».")
        .supportedFamilies([.systemSmall])
    }
}

struct PillsView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        if snapshot.locked {
            LockedView()
        } else if snapshot.pills.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "pills").font(.title2).foregroundStyle(WTheme.blue)
                Text("Откройте приложение, чтобы настроить приёмы")
                    .font(.caption).multilineTextAlignment(.center)
            }
            .widgetURL(WidgetShared.diaryURL)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Таблетки").font(.caption.weight(.semibold)).foregroundStyle(WTheme.secondaryText)
                VStack(spacing: snapshot.pills.count > 2 ? 4 : 6) {
                    ForEach(snapshot.pills) { pill in
                        PillButton(pill: pill, dayKey: snapshot.dayKey, showWhenLocked: snapshot.showWhenLocked, count: snapshot.pills.count)
                    }
                }
                Spacer(minLength: 0)
            }
            .widgetURL(WidgetShared.diaryURL)
        }
    }
}

struct PillButton: View {
    let pill: WidgetSnapshot.Pill
    let dayKey: String
    let showWhenLocked: Bool
    let count: Int

    /// Three or four pills: one row each, so the names fit.
    private var isRow: Bool { count > 2 }
    private var height: CGFloat { count == 1 ? 96 : count == 2 ? 50 : 26 }

    var body: some View {
        if let takenAt = pill.takenAt {
            // Unmarking needs a confirmation, so it happens in the app.
            Link(destination: WidgetShared.diaryURL) {
                label(icon: "checkmark.circle.fill", detail: Text(takenAt, style: .time),
                      foreground: WTheme.greenText, background: WTheme.greenTint, border: .clear)
            }
            .accessibilityLabel(Text("\(pill.title): отмечено"))
        } else {
            Button(intent: MarkPillIntent(slot: pill.slot, dayKey: dayKey)) {
                label(icon: "circle", detail: Text("Отметить"),
                      foreground: .primary, background: .clear, border: WTheme.buttonBorder)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Отметить: \(pill.title)"))
        }
    }

    @ViewBuilder
    private func label(icon: String, detail: Text, foreground: Color, background: Color,
                       border: Color) -> some View {
        Group {
            if isRow {
                HStack(spacing: 5) {
                    Image(systemName: icon).font(.caption.weight(.bold))
                    Text(pill.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        .privacySensitive(!showWhenLocked)
                    Spacer(minLength: 2)
                    if pill.takenAt != nil { detail.font(.caption2).privacySensitive(!showWhenLocked) }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: icon).font(.caption.weight(.bold))
                        Text(pill.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .privacySensitive(!showWhenLocked)
                    }
                    detail.font(.caption2).privacySensitive(!showWhenLocked)
                }
            }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, isRow ? 8 : 10)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: isRow ? 9 : 12))
        .overlay(RoundedRectangle(cornerRadius: isRow ? 9 : 12).strokeBorder(border, lineWidth: 1.5))
    }
}

/// Marks a pill as taken from the widget. The mark waits in the shared inbox
/// until the app saves it to the pill file on its next start.
struct MarkPillIntent: AppIntent {
    static let title: LocalizedStringResource = "Отметить таблетку"
    static let isDiscoverable = false

    @Parameter(title: "Приём") var slot: String
    @Parameter(title: "День") var dayKey: String

    init() {}
    init(slot: String, dayKey: String) {
        self.slot = slot
        self.dayKey = dayKey
    }

    func perform() async throws -> some IntentResult {
        let now = Date.now
        // A button left over from yesterday does nothing after midnight.
        guard dayKey == WidgetShared.dayKey(for: now) else { return .result() }
        var inbox = WidgetPillInbox.load()
        inbox.add(slot: slot, dayKey: dayKey, at: now)
        try inbox.save()
        if var snapshot = WidgetSnapshot.load(), !snapshot.locked, snapshot.dayKey == dayKey,
           let index = snapshot.pills.firstIndex(where: { $0.slot == slot }), snapshot.pills[index].takenAt == nil,
           let url = WidgetShared.snapshotURL {
            snapshot.pills[index].takenAt = now
            try? WidgetShared.write(try snapshot.encoded(), to: url)
        }
        return .result()
    }
}
