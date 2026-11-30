//
//  Libre2PlusEUSource.swift
//
//  FreeStyle Libre 2 Plus (EU) over Bluetooth, directly from the sensor.
//  No network: no Abbott cloud, no LibreLinkUp, no Nightscout, no Apple Health.
//
//  The Bluetooth protocol (service FDE3, write F001, notify F002, unlock
//  payload written after characteristic discovery, unlock count reset on a
//  successful NFC enable and incremented per connection, 46-byte frames from
//  three notifications) follows xDrip4iOS (GPL-3.0),
//  https://github.com/JohanDegraeve/xdripswift,
//  xDrip/BluetoothTransmitter/CGM/Libre/Libre2/CGMLibre2Transmitter.swift and
//  xDrip/BluetoothTransmitter/Generic/BluetoothTransmitter.swift at commit f7447f1.
//  The CoreBluetooth code itself is written for GlucoDiary and, unlike
//  xDrip4iOS, uses CoreBluetooth state restoration.
//

import Foundation
import Combine
import CoreBluetooth

@MainActor
final class Libre2PlusEUSource: NSObject, GlucoseSource {
    let identifier = "libre2plus-eu"
    let title = "FreeStyle Libre 2 Plus (EU)"

    static let restoreIdentifier = "GlucoDiary.libre2plus.central"

    private let stateSubject = CurrentValueSubject<SensorConnectionState, Never>(.notPaired)
    private let infoSubject = CurrentValueSubject<SensorInfo?, Never>(nil)
    private let readingsSubject = PassthroughSubject<[SensorReading], Never>()

    var state: SensorConnectionState { stateSubject.value }
    var statePublisher: AnyPublisher<SensorConnectionState, Never> { stateSubject.eraseToAnyPublisher() }
    var sensorInfo: SensorInfo? { infoSubject.value }
    var sensorInfoPublisher: AnyPublisher<SensorInfo?, Never> { infoSubject.eraseToAnyPublisher() }
    var readingsPublisher: AnyPublisher<[SensorReading], Never> { readingsSubject.eraseToAnyPublisher() }

    private let pairingURL: URL
    private var pairing: Libre2Pairing? {
        didSet { infoSubject.send(pairing.map(info)) }
    }
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var assembler = Libre2FrameAssembler()
    private let clock = ContinuousClock()
    #if canImport(CoreNFC)
    private var nfc: Libre2NFCReader?
    #endif
    /// Frames that failed decryption since the last good one (shown in Settings).
    private(set) var failedFrames = 0
    private var lastWearMinutes: Int?

    init(pairingURL: URL? = nil) {
        self.pairingURL = pairingURL ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("sensor-libre2plus-v1.json")
        super.init()
    }

    // MARK: GlucoseSource

    func start() {
        guard central == nil else { return }
        pairing = loadPairing()
        guard pairing != nil else {
            stateSubject.send(.notPaired)
            return
        }
        stateSubject.send(.searching)
        makeCentral()
    }

    func connect() {
        #if canImport(CoreNFC)
        guard nfc == nil else { return }
        let reader = Libre2NFCReader()
        nfc = reader
        stateSubject.send(.scanningNFC)
        Task {
            defer { nfc = nil }
            do {
                let result = try await reader.scan()
                closeConnection()
                var newPairing = result.pairing
                newPairing.unlockCount = 0 // xDrip4iOS: reset after a successful enable
                try savePairing(newPairing)
                pairing = newPairing
                failedFrames = 0
                lastWearMinutes = nil
                deliver(result.readings, pairing: newPairing)
                stateSubject.send(.searching)
                if central == nil { makeCentral() } else { resume() }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                stateSubject.send(pairing == nil ? .failed(message) : .failed(message + " " + String(localized: "Прежний сенсор остаётся подключённым.")))
                if pairing != nil { resume() }
            }
        }
        #else
        stateSubject.send(.failed(String(localized: "NFC недоступно.")))
        #endif
    }

    var canReadStoredHistory: Bool {
        #if canImport(CoreNFC)
        return pairing != nil && Libre2NFCReader.isAvailable
        #else
        return false
        #endif
    }

    /// NFC read of the paired sensor's memory: the last 16 minutes minute by
    /// minute and about 8 hours in 15-minute steps. The same checks as pairing
    /// apply (sensor type, CRC, state, calibration); another sensor is rejected.
    /// The Bluetooth connection and the pairing are not changed.
    func readStoredHistory() async throws -> [SensorReading] {
        #if canImport(CoreNFC)
        guard let pairing else { throw StoredHistoryUnsupported() }
        guard nfc == nil else { throw Libre2NFCReader.ScanError(message: String(localized: "Сканирование уже идёт.")) }
        let reader = Libre2NFCReader()
        nfc = reader
        let previous = stateSubject.value
        stateSubject.send(.scanningNFC)
        defer {
            nfc = nil
            if stateSubject.value == .scanningNFC { stateSubject.send(previous) }
        }
        let result = try await reader.scan(mode: .readHistory(sensorUID: pairing.sensorUID))
        let readings = sensorReadings(result.readings, pairing: pairing)
        noteNewest(result.readings, pairing: pairing)
        return readings
        #else
        throw StoredHistoryUnsupported()
        #endif
    }

    func disconnect() {
        closeConnection()
        pairing = nil
        try? FileManager.default.removeItem(at: pairingURL)
        stateSubject.send(.notPaired)
    }

    // MARK: Connection

    private func makeCentral() {
        // The restore identifier lets iOS relaunch the app in the background
        // when the sensor sends data after the app was terminated by the system.
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
                                             CBCentralManagerOptionShowPowerAlertKey: true])
    }

    private var connectOptions: [String: Any] {
        [CBConnectPeripheralOptionNotifyOnConnectionKey: true,
         CBConnectPeripheralOptionNotifyOnDisconnectionKey: true]
    }

    /// Reconnects to the known peripheral, or scans for it after a new NFC scan.
    private func resume() {
        guard let central, central.state == .poweredOn, let pairing else { return }
        if let peripheral, peripheral.identifier == pairing.peripheralIdentifier {
            if peripheral.state == .connected, let streaming = restoredStreamingCharacteristic(peripheral) {
                // Restored by iOS while already streaming: keep listening, do not unlock again.
                writeCharacteristic = streaming
                stateSubject.send(.connected)
            } else if peripheral.state == .connected {
                peripheral.discoverServices([CBUUID(string: Libre2Protocol.serviceUUID)])
            } else if peripheral.state != .connecting {
                stateSubject.send(.connecting)
                central.connect(peripheral, options: connectOptions)
            }
            return
        }
        if let id = pairing.peripheralIdentifier,
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            use(known)
            stateSubject.send(.connecting)
            // A pending connection does not time out: iOS connects when the sensor is in range.
            central.connect(known, options: connectOptions)
            return
        }
        stateSubject.send(.searching)
        if !central.isScanning {
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    /// The write characteristic, if the receive characteristic is already notifying.
    private func restoredStreamingCharacteristic(_ peripheral: CBPeripheral) -> CBCharacteristic? {
        let service = peripheral.services?.first { $0.uuid == CBUUID(string: Libre2Protocol.serviceUUID) }
        let characteristics = service?.characteristics ?? []
        guard characteristics.contains(where: {
            $0.uuid == CBUUID(string: Libre2Protocol.receiveCharacteristicUUID) && $0.isNotifying
        }) else { return nil }
        return characteristics.first { $0.uuid == CBUUID(string: Libre2Protocol.writeCharacteristicUUID) }
    }

    private func use(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        assembler.reset()
    }

    private func closeConnection() {
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        writeCharacteristic = nil
        assembler.reset()
    }

    /// The advertised name identifies the scanned sensor: "ABBOTT" + serial for
    /// C6 (xDrip4iOS compares the last nine characters), the MAC address for 7F.
    nonisolated static func nameMatches(_ name: String?, pairing: Libre2Pairing) -> Bool {
        guard let name else { return false }
        if pairing.type?.usesMacAddressAsBluetoothName == true {
            return name.caseInsensitiveCompare(pairing.expectedName) == .orderedSame
        }
        return name.uppercased().hasPrefix("ABBOTT")
            && name.suffix(9).uppercased() == pairing.serial.suffix(9).uppercased()
    }

    private func sendUnlock(to peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        guard var pairing else { return }
        pairing.unlockCount &+= 1
        do { try savePairing(pairing) } catch { /* the count is also kept in memory */ }
        self.pairing = pairing
        guard let payload = Libre2Protocol.streamingUnlockPayload(
            sensorUID: pairing.sensorUID, info: pairing.patchInfo,
            enableTime: pairing.unlockCode, unlockCount: pairing.unlockCount) else { return }
        peripheral.writeValue(Data(payload), for: characteristic, type: .withResponse)
    }

    // MARK: Data

    private func received(_ fragment: Data) {
        guard let pairing else { return }
        switch assembler.append(fragment, arrival: clock.now) {
        case .incomplete, .oversized:
            return
        case .complete(let frame):
            let arrival = Date.now
            do {
                let decrypted = try Libre2Protocol.decryptBLE(sensorUID: pairing.sensorUID, data: frame)
                if let wear = Libre2Protocol.wearMinutes(decryptedBLE: decrypted),
                   let maxDays = pairing.type?.maxSensorAgeInDays, Double(wear) >= maxDays * 1440 {
                    stateSubject.send(.failed(String(localized: "Срок сенсора истёк. Показания больше не сохраняются.")))
                    return
                }
                let readings = try Libre2Protocol.parseBLE(decrypted, parameters: pairing.parameters,
                                                           newestReadingDate: arrival)
                lastWearMinutes = Libre2Protocol.wearMinutes(decryptedBLE: decrypted)
                failedFrames = 0
                // A valid frame without a current value: say so, store nothing.
                stateSubject.send(readings.isEmpty ? .connectedNoValue : .connected)
                deliver(readings, pairing: pairing)
            } catch {
                // Never store anything from a frame that fails decryption or validation.
                failedFrames += 1
                if failedFrames >= 3 {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    stateSubject.send(.failed(message + " " + String(localized: "Если ошибка повторяется, отключите сенсор и подключите его заново.")))
                }
            }
        }
    }

    private func deliver(_ raw: [LibreRawReading], pairing: Libre2Pairing) {
        guard !raw.isEmpty else { return }
        readingsSubject.send(sensorReadings(raw, pairing: pairing))
        noteNewest(raw, pairing: pairing)
    }

    private func sensorReadings(_ raw: [LibreRawReading], pairing: Libre2Pairing) -> [SensorReading] {
        raw.map {
            SensorReading(date: $0.date, mgdl: ($0.mgdl * 10).rounded() / 10, serial: pairing.serial,
                          sensorMinute: $0.sensorMinute, source: identifier)
        }
    }

    private func noteNewest(_ raw: [LibreRawReading], pairing: Libre2Pairing) {
        if let newest = raw.max(by: { $0.sensorMinute < $1.sensorMinute }),
           newest.sensorMinute >= (lastWearMinutes ?? 0) {
            lastWearMinutes = newest.sensorMinute
            infoSubject.send(info(pairing))
        }
    }

    private func info(_ pairing: Libre2Pairing) -> SensorInfo {
        let wear = lastWearMinutes ?? pairing.wearMinutesAtPairing
        let reference = lastWearMinutes == nil ? pairing.pairedAt : Date.now
        return SensorInfo(serial: pairing.serial,
                          typeDescription: pairing.type?.description ?? pairing.typeRawValue,
                          startDate: reference.addingTimeInterval(-Double(wear) * 60),
                          maximumAge: pairing.type?.maxSensorAgeInDays.map { $0 * 86_400 },
                          pairedAt: pairing.pairedAt)
    }

    // MARK: Persistence

    private func loadPairing() -> Libre2Pairing? {
        guard let data = try? Data(contentsOf: pairingURL) else { return nil }
        return try? JSONDecoder().decode(Libre2Pairing.self, from: data)
    }

    private func savePairing(_ pairing: Libre2Pairing) throws {
        try FileManager.default.createDirectory(at: pairingURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(pairing).write(to: pairingURL, options: storageWriteOptions)
    }
}

// MARK: - CoreBluetooth delegates (delivered on the main queue)

extension Libre2PlusEUSource: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        MainActor.assumeIsolated {
            if pairing == nil { pairing = loadPairing() }
            if let id = pairing?.peripheralIdentifier, let match = restored.first(where: { $0.identifier == id }) {
                use(match)
            }
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            switch state {
            case .poweredOn:
                resume()
            case .poweredOff:
                stateSubject.send(.waiting(String(localized: "Bluetooth выключен.")))
            case .unauthorized:
                stateSubject.send(.failed(String(localized: "Нет доступа к Bluetooth. Разрешите его в Настройках iOS → GlucoDiary.")))
            case .unsupported:
                stateSubject.send(.failed(String(localized: "Bluetooth LE не поддерживается.")))
            default:
                break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated {
            guard var pairing, Self.nameMatches(name, pairing: pairing) else { return }
            central.stopScan()
            pairing.peripheralIdentifier = peripheral.identifier
            try? savePairing(pairing)
            self.pairing = pairing
            use(peripheral)
            stateSubject.send(.connecting)
            central.connect(peripheral, options: connectOptions)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            assembler.reset()
            peripheral.discoverServices([CBUUID(string: Libre2Protocol.serviceUUID)])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard pairing != nil, peripheral == self.peripheral else { return }
            central.connect(peripheral, options: connectOptions)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            writeCharacteristic = nil
            assembler.reset()
            guard pairing != nil, peripheral == self.peripheral else { return }
            // Libre 2 disconnects regularly; a pending connection resumes as soon as it is back in range.
            stateSubject.send(.waiting(String(localized: "Ожидание сенсора…")))
            central.connect(peripheral, options: connectOptions)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil,
                  let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: Libre2Protocol.serviceUUID) })
            else { return }
            peripheral.discoverCharacteristics([CBUUID(string: Libre2Protocol.writeCharacteristicUUID),
                                                CBUUID(string: Libre2Protocol.receiveCharacteristicUUID)], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil,
                  let write = service.characteristics?.first(where: { $0.uuid == CBUUID(string: Libre2Protocol.writeCharacteristicUUID) }),
                  let receive = service.characteristics?.first(where: { $0.uuid == CBUUID(string: Libre2Protocol.receiveCharacteristicUUID) })
            else { return }
            writeCharacteristic = write
            peripheral.setNotifyValue(true, for: receive)
            // Queue the unlock directly after the notification subscription. Waiting for CoreBluetooth's
            // notification-state callback can delay it long enough for Libre 2 to disconnect.
            sendUnlock(to: peripheral, characteristic: write)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = characteristic.value
        let isReceive = characteristic.uuid == CBUUID(string: Libre2Protocol.receiveCharacteristicUUID)
        MainActor.assumeIsolated {
            guard isReceive, error == nil, let value else { return }
            received(value)
        }
    }
}
