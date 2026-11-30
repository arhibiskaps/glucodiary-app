//
//  Libre2NFCReader.swift
//
//  NFC part of connecting a Libre 2 Plus EU sensor: read patch info and FRAM,
//  check everything, and only then enable Bluetooth streaming.
//
//  The command sequence (0xA1 patch info, system info, 43 FRAM blocks read
//  3 at a time, 0xA1 0x1E enable streaming with unlock code 42) is ported
//  from xDrip4iOS (GPL-3.0), https://github.com/JohanDegraeve/xdripswift,
//  xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreNFC.swift at commit
//  f7447f1 ("source : https://github.com/gui-dos/DiaBLE/tree/master/DiaBLE").
//  Changes: written for async/await; the raw read/write (backdoor) commands
//  are not ported; streaming is enabled only after the sensor type, FRAM
//  CRC, sensor state and calibration have been checked, so a failed check
//  leaves the sensor untouched.
//

import Foundation

/// Everything the Bluetooth part needs, produced by a successful NFC scan.
struct Libre2Pairing: Codable, Equatable {
    var sensorUID: Data
    var patchInfo: Data
    var serial: String
    var typeRawValue: String
    var parameters: Libre1DerivedAlgorithmParameters
    /// Bluetooth name to look for: the MAC address (7F) or "ABBOTT" + serial (C6).
    var expectedName: String
    var unlockCode: UInt32
    var unlockCount: UInt16
    var peripheralIdentifier: UUID?
    var pairedAt: Date
    /// Sensor age at the scan, to estimate the start date.
    var wearMinutesAtPairing: Int

    var type: LibreSensorType? { LibreSensorType(rawValue: typeRawValue) }
}

/// Checks an NFC scan result before anything is sent to the sensor.
/// Pure, so it is unit tested.
enum Libre2PairingCheck {
    struct Result {
        let pairing: Libre2Pairing
        /// Backfill from the FRAM: up to about 8 hours.
        let readings: [LibreRawReading]
    }

    /// - Parameter expectedSensorUID: when reading the history of the paired
    ///   sensor, any other sensor is rejected before anything is decoded.
    static func validate(sensorUID: Data, patchInfo: Data, encryptedFRAM: [UInt8], now: Date,
                         expectedSensorUID: Data? = nil) throws -> Result {
        if let expectedSensorUID, expectedSensorUID != sensorUID { throw Libre2Error.otherSensor }
        guard sensorUID.count == 8, patchInfo.count >= 6, encryptedFRAM.count >= 344 else {
            throw Libre2Error.shortData
        }
        guard let type = LibreSensorType.type(patchInfo: patchInfo) else {
            throw Libre2Error.unsupportedSensor(String(localized: "с кодом \(String(format: "%02X", patchInfo[patchInfo.startIndex]))"))
        }
        guard type.isSupportedByGlucoDiary else { throw Libre2Error.unsupportedSensor(type.description) }
        guard let serial = LibreSensorSerialNumber.serialNumber(uid: sensorUID, type: type) else {
            throw Libre2Error.shortData
        }
        guard let fram = PreLibre2.decryptFRAM(Array(sensorUID), Array(patchInfo), encryptedFRAM) else {
            throw Libre2Error.shortData
        }
        // Not checked upstream before deriving the calibration: a damaged read must not calibrate anything.
        guard LibreCRC.isValidFRAM(fram) else { throw Libre2Error.crcMismatch }
        let state = LibreSensorState(stateByte: fram[4])
        guard state == .ready else { throw Libre2Error.sensorNotReady(state.russianDescription) }
        guard let parameters = Libre1DerivedAlgorithmParameters(bytes: fram, serialNumber: serial) else {
            throw Libre2Error.calibrationUnavailable
        }
        guard let content = Libre2Protocol.parseFRAM(fram, parameters: parameters, now: now) else {
            throw Libre2Error.shortData
        }
        if let maxDays = type.maxSensorAgeInDays, Double(content.wearMinutes) >= maxDays * 1440 {
            throw Libre2Error.sensorNotReady(LibreSensorState.expired.russianDescription)
        }
        let pairing = Libre2Pairing(
            sensorUID: sensorUID, patchInfo: patchInfo, serial: serial, typeRawValue: type.rawValue,
            parameters: parameters, expectedName: "ABBOTT" + serial,
            unlockCode: Libre2Protocol.unlockCode, unlockCount: 0, peripheralIdentifier: nil,
            pairedAt: now, wearMinutesAtPairing: content.wearMinutes)
        return Result(pairing: pairing, readings: content.readings)
    }
}

#if canImport(CoreNFC)
@preconcurrency import CoreNFC

@MainActor
final class Libre2NFCReader: NSObject {
    private var session: NFCTagReaderSession?
    private var continuation: CheckedContinuation<Libre2PairingCheck.Result, Error>?
    private var result: Libre2PairingCheck.Result?
    private var failure: Error?
    private var mode: Mode = .pair
    private let retries = 10 // ConstantsLibre.retryAttemptsForLibre2NFCScans

    enum Mode: Equatable {
        /// Validate the sensor and switch on Bluetooth streaming for GlucoDiary.
        case pair
        /// Only read the memory of the already paired sensor (about 8 hours of
        /// history). Sends no enable command, so the Bluetooth link is untouched.
        case readHistory(sensorUID: Data)
    }

    static var isAvailable: Bool { NFCTagReaderSession.readingAvailable }

    struct ScanError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func scan(mode: Mode = .pair) async throws -> Libre2PairingCheck.Result {
        guard Self.isAvailable else {
            throw ScanError(message: String(localized: "Этот iPhone не поддерживает чтение NFC."))
        }
        guard continuation == nil else { throw ScanError(message: String(localized: "Сканирование уже идёт.")) }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            self.mode = mode
            self.result = nil
            self.failure = nil
            guard let session = NFCTagReaderSession(pollingOption: [.iso15693], delegate: self, queue: .main) else {
                finish()
                return
            }
            session.alertMessage = String(localized: "Поднесите верхнюю часть iPhone к сенсору и не двигайте его.")
            self.session = session
            session.begin()
        }
    }

    private func finish() {
        let continuation = self.continuation
        self.continuation = nil
        session = nil
        if let result {
            continuation?.resume(returning: result)
        } else {
            continuation?.resume(throwing: failure ?? ScanError(message: String(localized: "Сканирование не завершено.")))
        }
    }

    private func process(_ tag: NFCISO15693Tag, session: NFCTagReaderSession) async {
        do {
            var attempt = 0
            while true {
                do {
                    try await session.connect(to: .iso15693(tag))
                    break
                } catch {
                    attempt += 1
                    guard attempt <= retries else { throw error }
                    session.alertMessage = String(localized: "Повторная попытка \(attempt)/\(retries)…")
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
            }

            var patchInfo = Data()
            attempt = 0
            while true {
                do {
                    // Libre 3 workaround in xDrip4iOS: call A1 before systemInfo
                    patchInfo = try await tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA1,
                                                            customRequestParameters: Data())
                    _ = try await tag.systemInfo(requestFlags: .highDataRate)
                    break
                } catch {
                    attempt += 1
                    guard attempt <= retries else { throw error }
                    session.alertMessage = String(localized: "Повторная попытка \(attempt)/\(retries)…")
                }
            }
            if let refreshed = try? await tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA1,
                                                            customRequestParameters: Data()) {
                patchInfo = refreshed
            }

            // Read FRAM blocks: 43 blocks of 8 bytes, 3 per request.
            var fram = [UInt8]()
            var start = 0
            while start < 43 {
                let end = min(start + 2, 42)
                let blocks = try await tag.readMultipleBlocks(requestFlags: [.highDataRate, .address],
                                                              blockRange: NSRange(start ... end))
                for block in blocks { fram += Array(block) }
                start = end + 1
            }

            let sensorUID = Data(tag.identifier.reversed())
            var expected: Data?
            if case .readHistory(let uid) = mode { expected = uid }
            let checked = try Libre2PairingCheck.validate(sensorUID: sensorUID, patchInfo: patchInfo,
                                                          encryptedFRAM: fram, now: .now,
                                                          expectedSensorUID: expected)
            if expected != nil {
                result = checked
                session.alertMessage = String(localized: "Готово. История сенсора прочитана.")
                session.invalidate()
                return
            }

            guard let parameters = Libre2Protocol.enableStreamingParameters(patchInfo: patchInfo, sensorUID: sensorUID) else {
                throw Libre2Error.shortData
            }
            let response = try await tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA1,
                                                       customRequestParameters: parameters)
            guard response.count == 6 else {
                throw ScanError(message: String(localized: "Сенсор не включил Bluetooth. Попробуйте ещё раз."))
            }
            var pairing = checked.pairing
            if checked.pairing.type?.usesMacAddressAsBluetoothName == true {
                pairing.expectedName = response.reversed().map { String(format: "%02X", $0) }.joined()
            }
            result = Libre2PairingCheck.Result(pairing: pairing, readings: checked.readings)
            session.alertMessage = String(localized: "Готово. Сенсор подключается по Bluetooth.")
            session.invalidate()
        } catch {
            failure = error
            let message = (error as? LocalizedError)?.errorDescription ?? String(localized: "Не удалось прочитать сенсор.")
            session.invalidate(errorMessage: message)
        }
    }
}

extension Libre2NFCReader: NFCTagReaderSessionDelegate {
    nonisolated func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        let code = (error as? NFCReaderError)?.code
        MainActor.assumeIsolated {
            if result == nil, failure == nil {
                switch code {
                case .readerSessionInvalidationErrorUserCanceled:
                    failure = ScanError(message: String(localized: "Сканирование отменено."))
                case .readerSessionInvalidationErrorSessionTimeout:
                    failure = ScanError(message: String(localized: "Время сканирования истекло. Попробуйте ещё раз."))
                default:
                    failure = ScanError(message: String(localized: "Не удалось прочитать сенсор: \(error.localizedDescription)"))
                }
            }
            finish()
        }
    }

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard let first = tags.first, case .iso15693(let tag) = first else {
            session.invalidate(errorMessage: String(localized: "Это не сенсор FreeStyle Libre."))
            return
        }
        MainActor.assumeIsolated {
            _ = Task { await process(tag, session: session) }
        }
    }
}
#endif
