import Foundation
import Combine

/// A glucose value received from a sensor. Stored apart from the diary
/// (see SensorReadingStore); the diary file is never touched.
struct SensorReading: Codable, Equatable, Identifiable {
    /// When the value was measured.
    let date: Date
    /// As reported by the sensor's local algorithm, mg/dL.
    let mgdl: Double
    /// Serial number of the sensor that produced it.
    let serial: String
    /// The sensor's own age counter in minutes; with `serial` it identifies a
    /// reading, so the same value received twice is stored once.
    let sensorMinute: Int
    /// Which GlucoseSource produced it, e.g. "libre2plus-eu".
    let source: String

    var id: String { "\(serial)#\(sensorMinute)" }
    var mmol: Double { mgdl / SensorUnits.mgdlPerMmol }
}

enum SensorUnits {
    static let mgdlPerMmol = 18.0182
    /// Libre readers show LO / HI outside 40–500 mg/dL.
    static let displayRange = 40.0...500.0
}

enum SensorConnectionState: Equatable {
    /// No sensor connected.
    case notPaired
    /// Waiting for the NFC scan.
    case scanningNFC
    /// Paired; looking for the sensor over Bluetooth.
    case searching
    case connecting
    /// Bluetooth connection is up and unlocked.
    case connected
    /// Connected, but the sensor's latest data carries no glucose value
    /// (it withholds values at times). Nothing is stored or invented.
    case connectedNoValue
    /// Paired but out of range or Bluetooth unavailable; reconnects on its own.
    case waiting(String)
    /// Something failed; the message is shown to the user.
    case failed(String)
}

/// Static facts about the connected sensor.
struct SensorInfo: Codable, Equatable {
    var serial: String
    var typeDescription: String
    /// Derived from the sensor's age counter.
    var startDate: Date?
    var maximumAge: TimeInterval?
    var pairedAt: Date

    var endDate: Date? {
        guard let startDate, let maximumAge else { return nil }
        return startDate.addingTimeInterval(maximumAge)
    }
}

/// One kind of sensor connection. The diary, reports, storage and alarms only
/// talk to this protocol, so another sensor (for example a future
/// Libre3Source) can be added without changing them.
@MainActor
protocol GlucoseSource: AnyObject {
    /// Stable identifier, stored with each reading.
    var identifier: String { get }
    var title: String { get }

    var state: SensorConnectionState { get }
    var statePublisher: AnyPublisher<SensorConnectionState, Never> { get }
    var sensorInfo: SensorInfo? { get }
    var sensorInfoPublisher: AnyPublisher<SensorInfo?, Never> { get }
    /// New readings as they arrive (possibly several at once, possibly
    /// already known ones: the store de-duplicates).
    var readingsPublisher: AnyPublisher<[SensorReading], Never> { get }

    /// Resume a previously paired sensor, e.g. after the app was relaunched.
    func start()
    /// Pair with a new sensor (for Libre 2: NFC scan, then Bluetooth).
    func connect()
    /// Forget the sensor and close the connection. Stored readings are kept.
    func disconnect()

    /// Whether the sensor's own stored history can be read now (Libre 2: NFC).
    var canReadStoredHistory: Bool { get }
    /// Reads the history kept in the paired sensor, without changing the
    /// connection. Returns validated readings only; throws on any failure.
    func readStoredHistory() async throws -> [SensorReading]
}

struct StoredHistoryUnsupported: LocalizedError {
    var errorDescription: String? { String(localized: "Этот сенсор не хранит историю, доступную для чтения.") }
}

extension GlucoseSource {
    var canReadStoredHistory: Bool { false }
    func readStoredHistory() async throws -> [SensorReading] { throw StoredHistoryUnsupported() }
}
