import SwiftUI

@main
@MainActor
struct GlucoDiaryApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = DiaryStore()
    @StateObject private var reminders = ReminderManager()
    @StateObject private var medications = MedicationStore()
    @StateObject private var lock = AppLock()
    @AppStorage(GlucoseUnit.key) private var unit = GlucoseUnit.mmol
    @AppStorage(CarbUnit.key) private var carbUnit = CarbUnit.breadUnits
    @AppStorage(RangeSettings.lowKey) private var low = RangeSettings.defaultLow
    @AppStorage(RangeSettings.highKey) private var high = RangeSettings.defaultHigh
    @AppStorage(WidgetShared.showWhenLockedKey) private var showWhenLocked = false

    private var lockMode: LockWindowPresenter.Mode {
        lock.isLocked ? .locked : lock.isEnabled && scenePhase != .active ? .cover : .none
    }

    private var widgetSnapshot: WidgetSnapshot {
        WidgetSync.snapshot(entries: store.loadError == nil ? store.entries : [], medications: medications,
                            locked: lock.isEnabled, unit: unit, carbUnit: carbUnit, low: low, high: high,
                            showWhenLocked: showWhenLocked)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .accessibilityHidden(lockMode != .none)
                .environmentObject(store)
                .environmentObject(reminders)
                .environmentObject(medications)
                .environmentObject(lock)
                .overlay {
                    if lock.isLocked {
                        LockScreen().environmentObject(lock)
                    } else if lock.isEnabled && scenePhase != .active {
                        PrivacyCover()
                    }
                }
                .tint(Theme.blue)
                .onChange(of: store.entries, initial: true) { _, entries in
                    reminders.update(entries: entries, storageAvailable: store.loadError == nil)
                }
                .onChange(of: lockMode, initial: true) { _, mode in
                    LockWindowPresenter.shared.show(mode, lock: lock)
                }
                .onChange(of: widgetSnapshot, initial: true) { _, snapshot in
                    WidgetSync.publish(snapshot)
                }
                .onChange(of: store.loadError) { _, error in
                    reminders.update(entries: store.entries, storageAvailable: error == nil)
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        WidgetSync.takeInbox(into: medications)
                        reminders.update(entries: store.entries, storageAvailable: store.loadError == nil)
                        Task { await lock.unlockAutomatically() }
                    } else if phase == .background {
                        lock.lockIfEnabled()
                    }
                }
        }
    }
}
