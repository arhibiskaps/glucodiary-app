import SwiftUI
import Combine

/// Single source for the report range keys and defaults (used by @AppStorage).
enum RangeSettings {
    static let lowKey = "rangeLow"
    static let highKey = "rangeHigh"
    static let defaultLow = 3.9
    static let defaultHigh = 10.0
}

enum Theme {
    static let blue = Color(red: 0.04, green: 0.40, blue: 0.76)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)

    static func glucoseColor(_ value: Double, low: Double, high: Double) -> Color {
        value < low ? .red : value > high ? .orange : .green
    }

    static func glucoseLabel(_ value: Double, low: Double, high: Double) -> String {
        value < low ? String(localized: "Ниже диапазона") : value > high ? String(localized: "Выше диапазона") : String(localized: "В диапазоне")
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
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
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DaySelector: View {
    @Binding var date: Date
    private var canGoForward: Bool {
        Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: .now)
    }
    var body: some View {
        HStack(spacing: 8) {
            Button {
                move(-1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Предыдущий день")
            DatePicker("Дата", selection: $date, in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            Button {
                move(1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .disabled(!canGoForward)
            .accessibilityLabel("Следующий день")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color(uiColor: .tertiarySystemFill))
    }
    private func move(_ amount: Int) {
        if let newDate = Calendar.current.date(byAdding: .day, value: amount, to: date) {
            date = min(newDate, .now)
        }
    }
}

struct MetricValue: View {
    let title: LocalizedStringKey
    let value: String
    let unit: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(unit).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
