import SwiftUI
import Combine
import UIKit

/// Single source for the report range keys and defaults (used by @AppStorage).
enum RangeSettings {
    static let lowKey = "rangeLow"
    static let highKey = "rangeHigh"
    static let defaultLow = 3.9
    static let defaultHigh = 10.0
}

/// Design v2: warm off-white, bordered cards, big rounded numerals.
/// Every colour adapts to dark mode. Range colours always come with a text
/// label, so they never have to be told apart by colour alone.
enum Theme {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }

    static let background = dynamic(0xFAF8F5, 0x121212)
    static let surface = dynamic(0xFFFFFF, 0x1E1E1E)
    static let border = dynamic(0xECE7DF, 0x2E2E2E)
    static let buttonBorder = dynamic(0xD9D3C9, 0x3A3A3A)
    static let secondaryText = dynamic(0x5F5B55, 0xADADAD)
    static let blue = dynamic(0x0A66C2, 0x5AA5F2)
    static let blueTint = dynamic(0xE7F0FA, 0x1B2A3B)
    static let blueText = dynamic(0x0A5BAD, 0x9CC8F7)
    static let onBlue = dynamic(0xFFFFFF, 0x0B1F33)
    static let green = dynamic(0x2E8540, 0x5BC46B)
    static let greenTint = dynamic(0xE6F2E7, 0x1C2E1F)
    static let greenText = dynamic(0x1E6B2A, 0x93DC9D)
    static let orange = dynamic(0xC2410C, 0xF08A4B)
    static let orangeTint = dynamic(0xFBEDE4, 0x33241A)
    static let orangeText = dynamic(0x9A3412, 0xF5B183)
    static let red = dynamic(0xC62828, 0xF07070)
    static let redTint = dynamic(0xFBE9E9, 0x351C1C)
    static let redText = dynamic(0xA21B1B, 0xF5A3A3)
    static let chartLine = dynamic(0xC9C2B8, 0x4A4A4A)
    /// Sensor data is always drawn in purple, so it is never mistaken for a
    /// manual measurement.
    static let sensor = dynamic(0x7B3FC4, 0xB48CF0)
    static let sensorTint = dynamic(0xF1EAFA, 0x2A2238)
    static let sensorText = dynamic(0x6A31B0, 0xC9AEF5)

    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .rounded)
    }

    static func glucoseColor(_ value: Double, low: Double, high: Double) -> Color {
        value < low ? red : value > high ? orange : green
    }

    static func glucoseLabel(_ value: Double, low: Double, high: Double) -> String {
        value < low ? String(localized: "Ниже диапазона") : value > high ? String(localized: "Выше диапазона") : String(localized: "В диапазоне")
    }
}

/// "В диапазоне" / "Ниже" / "Выше" chip: icon, text and colour together.
struct RangeChip: View {
    let value: Double
    let low: Double
    let high: Double
    var body: some View {
        let below = value < low, above = value > high
        Label(Theme.glucoseLabel(value, low: low, high: high),
              systemImage: below ? "arrow.down" : above ? "arrow.up" : "checkmark")
            .font(.body.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(below ? Theme.redText : above ? Theme.orangeText : Theme.greenText)
            .background(below ? Theme.redTint : above ? Theme.orangeTint : Theme.greenTint,
                        in: Capsule())
    }
}

struct Panel<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1))
    }
}

/// Big blue action button (Новая запись, Сохранить).
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.bold))
            .foregroundStyle(Theme.onBlue)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Theme.blue.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Selectable chip (context, insulin type, period).
struct ChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Theme.blueText : Color.primary)
                .background(selected ? Theme.blueTint : Theme.surface,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Theme.blue : Theme.buttonBorder, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// Form/List screens on the v2 background.
    func v2Background() -> some View {
        scrollContentBackground(.hidden).background(Theme.background)
    }
}

struct InfoNote: View {
    private let text: Text
    init(text: LocalizedStringKey) { self.text = Text(text) }
    /// For text that is already localized.
    init(verbatim: String) { self.text = Text(verbatim) }
    var body: some View {
        Label { text } icon: { Image(systemName: "info.circle") }
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Round ‹ › day buttons around a compact date picker (v2).
struct DaySelector: View {
    @Binding var date: Date
    private var canGoForward: Bool {
        Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: .now)
    }
    var body: some View {
        HStack(spacing: 8) {
            DayStepButton(systemImage: "chevron.left", label: "Предыдущий день") { move(-1) }
            DatePicker("Дата", selection: $date, in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            DayStepButton(systemImage: "chevron.right", label: "Следующий день") { move(1) }
                .disabled(!canGoForward)
        }
    }
    private func move(_ amount: Int) {
        if let newDate = Calendar.current.date(byAdding: .day, value: amount, to: date) {
            date = min(newDate, .now)
        }
    }
}

struct DayStepButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.bold))
                .foregroundStyle(isEnabled ? Theme.blue : Theme.secondaryText.opacity(0.5))
                .frame(width: 48, height: 48)
                .background(Theme.surface, in: Circle())
                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct MetricValue: View {
    let title: LocalizedStringKey
    let value: String
    let unit: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(Theme.number(28)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(unit).font(.subheadline).foregroundStyle(Theme.secondaryText)
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A small bordered tile holding one MetricValue.
struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let unit: LocalizedStringKey
    var body: some View {
        MetricValue(title: title, value: value, unit: unit)
            .padding(.horizontal, 12).padding(.vertical, 14)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1))
    }
}

/// Keeps a selected day on "today" when the calendar day changes while the
/// app stays in memory (backgrounded overnight, or open past midnight).
/// A past day the user chose on purpose is not changed.
private struct FollowsToday: ViewModifier {
    @Binding var date: Date
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = Date.now

    func body(content: Content) -> some View {
        content
            .onAppear(perform: rollOver)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { rollOver() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .receive(on: DispatchQueue.main)) { _ in rollOver() }
    }

    private func rollOver() {
        let now = Date.now
        if let next = DiaryStats.followToday(selected: date, previousToday: today, now: now) {
            date = next
        }
        today = now
    }
}

extension View {
    func followsToday(_ date: Binding<Date>) -> some View {
        modifier(FollowsToday(date: date))
    }
}
