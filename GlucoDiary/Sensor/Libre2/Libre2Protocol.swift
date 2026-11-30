//
//  Libre2Protocol.swift
//
//  Libre 2 commands, Bluetooth decryption and parsing.
//
//  Ported to GlucoDiary from xDrip4iOS (GPL-3.0),
//  https://github.com/JohanDegraeve/xdripswift, at commit f7447f1, files
//   - xDrip/BluetoothTransmitter/CGM/Libre/Utilities/Libre2BLEUtilities.swift
//   - xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreNFC.swift (nfcCommand;
//     "source : https://github.com/gui-dos/DiaBLE/tree/master/DiaBLE")
//   - xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreDataParser.swift
//     (parseLibre1Data, dateOfMostRecentHistoryValue, "source dabear")
//   - xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreMeasurement.swift (raw byte layout)
//  Changes:
//   - Readings keep the sensor's own minute counter so they can be
//     de-duplicated; no smoothing, no gap filling, no cross-session
//     raw-value history: only values the sensor actually reported are kept.
//   - A reading is produced only with calibration parameters derived from
//     the sensor's FRAM (never from the uncalibrated raw value).
//   - Inputs are length-checked so malformed data cannot crash.
//

import Foundation

/// One value reported by the sensor, before it is stored.
struct LibreRawReading: Equatable {
    /// Sensor age in minutes when the value was measured (the sensor's own counter).
    let sensorMinute: Int
    let date: Date
    let mgdl: Double
}

enum Libre2Error: LocalizedError, Equatable {
    case shortData
    case crcMismatch
    case implausibleValue
    case unsupportedSensor(String)
    case sensorNotReady(String)
    case calibrationUnavailable
    case otherSensor

    var errorDescription: String? {
        switch self {
        case .shortData: String(localized: "Неполные данные сенсора.")
        case .crcMismatch: String(localized: "Данные сенсора не прошли проверку (CRC). Ничего не сохранено.")
        case .implausibleValue: String(localized: "Сенсор передал недостоверное значение. Ничего не сохранено.")
        case .unsupportedSensor(let name): String(localized: "Сенсор \(name) не поддерживается. GlucoDiary работает только с FreeStyle Libre 2 Plus (EU).")
        case .sensorNotReady(let state): String(localized: "Подключение невозможно: \(state).")
        case .calibrationUnavailable: String(localized: "Не удалось получить калибровку сенсора. Ничего не сохранено. Отсканируйте сенсор ещё раз.")
        case .otherSensor: String(localized: "Это другой сенсор. Ничего не сохранено. Чтобы перейти на него, нажмите «Подключить другой сенсор».")
        }
    }
}

enum Libre2Protocol {
    /// fixed unlock code to use (xDrip4iOS LibreNFC.unlockCode)
    static let unlockCode: UInt32 = 42

    // Bluetooth service and characteristics (CGMLibre2Transmitter)
    static let serviceUUID = "FDE3"
    static let writeCharacteristicUUID = "F001"
    static let receiveCharacteristicUUID = "F002"
    static let frameLength = 46

    /// xDrip4iOS rejects a frame whose value exceeds 3000 mg/dL ("something is seriously wrong", issue 502).
    static let maximumPlausibleMgdl = 3000.0

    // MARK: NFC

    /// Parameters of the 0xA1 custom command that enables Bluetooth streaming.
    /// Enables Bluetooth on Libre 2. Returns peripheral MAC address to connect to.
    /// unlockCode could be any 32 bit value. The unlockCode and sensor Uid / patchInfo
    /// will have also to be provided to the login function when connecting to peripheral.
    static func enableStreamingParameters(patchInfo: Data, sensorUID: Data, unlockCode: UInt32 = unlockCode) -> Data? {
        guard patchInfo.count >= 6, sensorUID.count >= 6 else { return nil }
        let subcommand: UInt8 = 0x1E // enableStreaming
        let b: [UInt8] = [
            UInt8(unlockCode & 0xFF),
            UInt8((unlockCode >> 8) & 0xFF),
            UInt8((unlockCode >> 16) & 0xFF),
            UInt8((unlockCode >> 24) & 0xFF)
        ]
        let info = Array(patchInfo)
        let y = UInt16(info[5], info[4]) ^ UInt16(b[1], b[0])
        let d = PreLibre2.usefulFunction(sensorUID: sensorUID, x: UInt16(subcommand), y: y)
        return Data([subcommand] + b + d)
    }

    // MARK: Bluetooth

    static func streamingUnlockPayload(sensorUID: Data, info: Data, enableTime: UInt32, unlockCount: UInt16) -> [UInt8]? {
        guard sensorUID.count >= 6, info.count >= 6 else { return nil }
        let info = Array(info)

        // First 4 bytes are just int32 of timestamp + unlockCount
        let time = enableTime &+ UInt32(unlockCount)
        let b: [UInt8] = [
            UInt8(time & 0xFF),
            UInt8((time >> 8) & 0xFF),
            UInt8((time >> 16) & 0xFF),
            UInt8((time >> 24) & 0xFF)
        ]

        // Then we need data of activation command and enable command that were sent to sensor
        let ad = PreLibre2.usefulFunction(sensorUID: sensorUID, x: 0x1b, y: 0x1b6a)
        let ed = PreLibre2.usefulFunction(sensorUID: sensorUID, x: 0x1e, y: UInt16(enableTime & 0xFFFF) ^ UInt16(info[5], info[4]))

        let t11 = UInt16(ed[1], ed[0]) ^ UInt16(b[3], b[2])
        let t12 = UInt16(ad[1], ad[0])
        let t13 = UInt16(ed[3], ed[2]) ^ UInt16(b[1], b[0])
        let t14 = UInt16(ad[3], ad[2])

        let t2 = PreLibre2.processCrypto(input: PreLibre2.prepareVariables2(sensorUID: sensorUID, i1: t11, i2: t12, i3: t13, i4: t14))

        let t31 = crc16([0xc1, 0xc4, 0xc3, 0xc0, 0xd4, 0xe1, 0xe7, 0xba, UInt8(t2[0] & 0xFF), UInt8((t2[0] >> 8) & 0xFF)]).byteSwapped
        let t32 = crc16([UInt8(t2[1] & 0xFF), UInt8((t2[1] >> 8) & 0xFF),
                         UInt8(t2[2] & 0xFF), UInt8((t2[2] >> 8) & 0xFF),
                         UInt8(t2[3] & 0xFF), UInt8((t2[3] >> 8) & 0xFF)]).byteSwapped
        let t33 = crc16([ad[0], ad[1], ad[2], ad[3], ed[0], ed[1]]).byteSwapped
        let t34 = crc16([ed[2], ed[3], b[0], b[1], b[2], b[3]]).byteSwapped

        let t4 = PreLibre2.processCrypto(input: PreLibre2.prepareVariables2(sensorUID: sensorUID, i1: t31, i2: t32, i3: t33, i4: t34))

        let res = [
            UInt8(t4[0] & 0xFF),
            UInt8((t4[0] >> 8) & 0xFF),
            UInt8(t4[1] & 0xFF),
            UInt8((t4[1] >> 8) & 0xFF),
            UInt8(t4[2] & 0xFF),
            UInt8((t4[2] >> 8) & 0xFF),
            UInt8(t4[3] & 0xFF),
            UInt8((t4[3] >> 8) & 0xFF)
        ]

        return [b[0], b[1], b[2], b[3], res[0], res[1], res[2], res[3], res[4], res[5], res[6], res[7]]
    }

    /// Decrypts a complete 46-byte Libre 2 BLE frame. Throws if the CRC does not match.
    static func decryptBLE(sensorUID: Data, data: Data) throws -> [UInt8] {
        guard sensorUID.count >= 6, data.count == frameLength else { throw Libre2Error.shortData }
        let bytes = Array(data)
        let d = PreLibre2.usefulFunction(sensorUID: sensorUID, x: 0x1b, y: 0x1b6a)
        let x = UInt16(d[1], d[0]) ^ UInt16(d[3], d[2]) | 0x63
        let y = UInt16(bytes[1], bytes[0]) ^ 0x63

        var key = [UInt8]()
        var initialKey = PreLibre2.processCrypto(input: PreLibre2.prepareVariables(sensorUID: sensorUID, x: x, y: y))

        for _ in 0 ..< 8 {
            key.append(UInt8(truncatingIfNeeded: initialKey[0]))
            key.append(UInt8(truncatingIfNeeded: initialKey[0] >> 8))
            key.append(UInt8(truncatingIfNeeded: initialKey[1]))
            key.append(UInt8(truncatingIfNeeded: initialKey[1] >> 8))
            key.append(UInt8(truncatingIfNeeded: initialKey[2]))
            key.append(UInt8(truncatingIfNeeded: initialKey[2] >> 8))
            key.append(UInt8(truncatingIfNeeded: initialKey[3]))
            key.append(UInt8(truncatingIfNeeded: initialKey[3] >> 8))
            initialKey = PreLibre2.processCrypto(input: initialKey)
        }

        let result = bytes[2...].enumerated().map { i, value in
            value ^ key[i]
        }

        guard crc16(Array(result.prefix(42))) == UInt16(result[42], result[43]) else {
            throw Libre2Error.crcMismatch
        }
        return result
    }

    /// Sensor age in minutes from a decrypted BLE frame.
    static func wearMinutes(decryptedBLE data: [UInt8]) -> Int? {
        guard data.count >= 44 else { return nil }
        return Int(UInt16(data[41], data[40]))
    }

    /// Parses a decrypted BLE frame: 7 recent values measured 0, 2, 4, 6, 7, 12
    /// and 15 minutes before the newest one.
    /// - newestReadingDate: when the frame arrived; the newest value is dated then.
    /// - Returns no readings if the newest value is 0 (as in xDrip4iOS).
    /// - Throws if any value is implausible, so a damaged frame stores nothing.
    static func parseBLE(_ data: [UInt8], parameters: Libre1DerivedAlgorithmParameters,
                         newestReadingDate: Date) throws -> [LibreRawReading] {
        guard let wearTimeMinutes = wearMinutes(decryptedBLE: data) else { throw Libre2Error.shortData }
        var readings: [LibreRawReading] = []
        for i in 0 ..< 7 {
            let raw = LibreCalibrationInfo.readBits(data, i * 4, 0, 0xe)
            let rawTemperature = LibreCalibrationInfo.readBits(data, i * 4, 0xe, 0xc) << 2
            let minutesAgo = [0, 2, 4, 6, 7, 12, 15][i]
            guard raw > 0 else {
                // if first (most recent) value has rawGlucose 0 then return empty array
                if i == 0 { return [] }
                continue
            }
            let mgdl = parameters.glucose(rawGlucose: raw, rawTemperature: rawTemperature)
            guard mgdl.isFinite, mgdl <= maximumPlausibleMgdl else { throw Libre2Error.implausibleValue }
            guard mgdl > 0 else {
                if i == 0 { return [] }
                continue
            }
            let minute = wearTimeMinutes - minutesAgo
            guard minute >= 0 else { continue }
            readings.append(LibreRawReading(sensorMinute: minute,
                                            date: newestReadingDate.addingTimeInterval(-60 * Double(minutesAgo)),
                                            mgdl: mgdl))
        }
        return readings
    }

    // MARK: FRAM (read once over NFC)

    struct FRAMContent {
        let state: LibreSensorState
        let wearMinutes: Int
        /// Newest first: up to 16 one-minute values, then up to 32 fifteen-minute values (about 8 hours).
        let readings: [LibreRawReading]
    }

    /// Parses decrypted FRAM in the Libre 1 layout. The caller checks the CRC first.
    static func parseFRAM(_ fram: [UInt8], parameters: Libre1DerivedAlgorithmParameters,
                          now: Date) -> FRAMContent? {
        guard fram.count >= 344 else { return nil }
        let indexTrend = Int(fram[26])
        let indexHistory = Int(fram[27])
        let sensorTimeInMinutes = 256 * Int(fram[317]) + Int(fram[316])
        let state = LibreSensorState(stateByte: fram[4])

        func reading(at offset: Int, minute: Int, date: Date) -> LibreRawReading? {
            // LibreMeasurement(bytes:): 13-bit raw glucose, 14-bit raw temperature
            let rawGlucose = (Int(fram[offset + 1] & 0x1F) << 8) + Int(fram[offset])
            let rawTemperature = (Int(fram[offset + 4] & 0x3F) << 8) + Int(fram[offset + 3])
            guard rawGlucose > 0, minute >= 0 else { return nil }
            let mgdl = parameters.glucose(rawGlucose: rawGlucose, rawTemperature: rawTemperature)
            guard mgdl.isFinite, mgdl > 0, mgdl <= maximumPlausibleMgdl else { return nil }
            return LibreRawReading(sensorMinute: minute, date: date, mgdl: mgdl)
        }

        var readings: [LibreRawReading] = []
        // trend: one value per minute, 16 values at offset 28
        guard indexTrend < 16, indexHistory < 32 else { return FRAMContent(state: state, wearMinutes: sensorTimeInMinutes, readings: []) }
        for index in 0 ..< 16 {
            var i = indexTrend - index - 1
            if i < 0 { i += 16 }
            let minute = sensorTimeInMinutes - index
            if let value = reading(at: 28 + i * 6, minute: minute,
                                   date: now.addingTimeInterval(-60 * Double(index))) {
                readings.append(value)
            }
        }

        // History values are updated every 15 minutes. Their corresponding time from start of the sensor
        // in minutes is 15, 30, 45, 60, ..., but the value is delivered three minutes later. Sometimes the
        // history index is incremented earlier than the minutes counter and they are not in sync.
        let nextHistoryIndexCalculatedFromMinutesCounter = ((sensorTimeInMinutes - 3) / 15) % 32
        var delay = (sensorTimeInMinutes - 3) % 15 + 3 // in minutes
        if nextHistoryIndexCalculatedFromMinutesCounter != indexHistory {
            delay -= 15
        }
        let oldestTrendMinute = readings.last?.sensorMinute ?? sensorTimeInMinutes
        for index in 0 ..< 32 {
            var i = indexHistory - index - 1
            if i < 0 { i += 32 }
            let minutesAgo = delay + 15 * index
            let minute = sensorTimeInMinutes - minutesAgo
            // only older than the trend, as in xDrip4iOS
            guard minute < oldestTrendMinute else { continue }
            if let value = reading(at: 124 + i * 6, minute: minute,
                                   date: now.addingTimeInterval(-60 * Double(minutesAgo))) {
                readings.append(value)
            }
        }
        return FRAMContent(state: state, wearMinutes: sensorTimeInMinutes, readings: readings)
    }

    // MARK: -

    /// Libre2BLEUtilities.crc16: seed 0xFFFF, reversed and byte swapped.
    private static func crc16(_ data: [UInt8]) -> UInt16 {
        LibreCRC.crc16(data, seed: 0xFFFF)
    }
}

//
//  Libre2FrameAssembler.swift
//  xdrip
//
//  Created by Paul Plant on 31/8/26.
//  Copyright © 2026 Johan Degraeve. All rights reserved.
//
//  Ported from xDrip4iOS (GPL-3.0), xDrip/BluetoothTransmitter/CGM/Libre/Libre2/Libre2FrameAssembler.swift.
//  Changes: diagnostic durations removed.
//

/// Reassembles the three CoreBluetooth notifications that normally make up one Libre 2 frame.
///
/// A completed buffer is cleared immediately. This allows a following frame to start without
/// waiting for the normal three-second inter-frame gap.
struct Libre2FrameAssembler {
    enum Result: Equatable {
        case incomplete
        case complete(Data)
        case oversized(receivedByteCount: Int)
    }

    private let expectedByteCount: Int
    private let assemblyTimeout: Duration

    private var buffer = Data()
    private var firstFragmentArrival: ContinuousClock.Instant?

    init(expectedByteCount: Int = Libre2Protocol.frameLength, assemblyTimeout: Duration = .seconds(3)) {
        self.expectedByteCount = expectedByteCount
        self.assemblyTimeout = assemblyTimeout
    }

    /// The fragment that reveals a timeout becomes the first fragment of the next frame.
    mutating func append(_ fragment: Data, arrival: ContinuousClock.Instant) -> Result {
        if let firstFragmentArrival,
           firstFragmentArrival.duration(to: arrival) > assemblyTimeout {
            reset()
        }

        if firstFragmentArrival == nil {
            firstFragmentArrival = arrival
        }

        buffer.append(fragment)

        guard buffer.count >= expectedByteCount else {
            return .incomplete
        }

        guard buffer.count == expectedByteCount else {
            let receivedByteCount = buffer.count
            reset()
            return .oversized(receivedByteCount: receivedByteCount)
        }

        let completedFrame = buffer
        reset()
        return .complete(completedFrame)
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        firstFragmentArrival = nil
    }
}
