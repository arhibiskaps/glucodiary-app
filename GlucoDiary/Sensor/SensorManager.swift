import Foundation
import Combine
import UIKit

/// Connects the active GlucoseSource to the reading store. Created at app
/// launch (also when iOS relaunches the app in the background for Bluetooth
/// state restoration), so it is a single shared instance.
@MainActor
final class SensorManager: ObservableObject {
    static let shared = SensorManager()

    @Published private(set) var state: SensorConnectionState
    @Published private(set) var info: SensorInfo?
    let store: SensorReadingStore
    let source: GlucoseSource
    /// Called with every batch of newly stored readings (SensorAlarmManager).
    var onNewReadings: (([SensorReading]) -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    init(source: GlucoseSource? = nil, store: SensorReadingStore? = nil) {
        let source = source ?? Libre2PlusEUSource()
        self.source = source
        self.store = store ?? SensorReadingStore()
        state = source.state
        info = source.sensorInfo
        source.statePublisher.removeDuplicates()
            .sink { [weak self] in self?.state = $0 }
            .store(in: &cancellables)
        source.sensorInfoPublisher.removeDuplicates()
            .sink { [weak self] in self?.info = $0 }
            .store(in: &cancellables)
        source.readingsPublisher
            .sink { [weak self] readings in
                guard let self else { return }
                let added = self.store.add(readings)
                if !added.isEmpty { self.onNewReadings?(added) }
            }
            .store(in: &cancellables)
    }

    enum HistoryResult: Equatable {
        case added(Int)
        case nothingNew
        case failed(String)
    }

    @Published private(set) var isReadingHistory = false

    var canReadStoredHistory: Bool { source.canReadStoredHistory }

    /// Fills gaps from the sensor's own memory. Only validated readings are
    /// stored; already stored ones are skipped by the store.
    func readStoredHistory() async -> HistoryResult {
        guard !isReadingHistory else { return .nothingNew }
        isReadingHistory = true
        defer { isReadingHistory = false }
        do {
            let readings = try await source.readStoredHistory()
            let added = store.add(readings)
            guard !added.isEmpty else { return .nothingNew }
            onNewReadings?(added)
            return .added(added.count)
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func start() { source.start() }
    func connect() { source.connect() }
    func disconnect() { source.disconnect() }

    var isPaired: Bool {
        if case .notPaired = state { return false }
        return info != nil
    }
}

/// Starts the sensor connection as early as possible, which CoreBluetooth
/// state restoration requires after a background relaunch.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            // Unit tests run inside the app; they must not touch Bluetooth.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                SensorManager.shared.start()
                SensorAlarmManager.shared.start()
            }
        }
        return true
    }
}
