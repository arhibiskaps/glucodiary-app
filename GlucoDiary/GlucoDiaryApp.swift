import SwiftUI

@main
@MainActor
struct GlucoDiaryApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = DiaryStore()
    @StateObject private var reminders = ReminderManager()
    @StateObject private var medications = MedicationStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(reminders)
                .environmentObject(medications)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .tint(Theme.blue)
                .onChange(of: store.entries, initial: true) { _, entries in
                    reminders.update(entries: entries, storageAvailable: store.loadError == nil)
                }
                .onChange(of: store.loadError) { _, error in
                    reminders.update(entries: store.entries, storageAvailable: error == nil)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        reminders.update(entries: store.entries, storageAvailable: store.loadError == nil)
                    }
                }
        }
    }
}
