//
//  LibreSensorType.swift
//
//  Ported to GlucoDiary from xDrip4iOS (GPL-3.0),
//  https://github.com/JohanDegraeve/xdripswift, files
//  xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreSensorType.swift and
//  LibreSensorState.swift (Created by Uwe Petersen on 31.07.16,
//  Copyright © 2016 Uwe Petersen. All rights reserved.) at commit f7447f1.
//  Changes: reduced to type detection, maximum age and the sensor state byte.
//  GlucoDiary only connects to the two Libre 2 Plus EU variants.
//

import Foundation

enum LibreSensorType: String {
    case libre1 = "DF"
    case libre1A2 = "A2"
    case libre2 = "9D"
    case libre2C5 = "C5"
    case libre2C6 = "C6" // EU Libre 2 Plus (May 2024)
    case libre27F = "7F" // EU Libre 2 Plus (May 2025)
    case libre27FNonPlus = "7F30" // EU Libre 2 (May 2025), source: https://github.com/gui-dos/DiaBLE
    case libreUS = "E5"
    case libreUSE6 = "E6"
    case libreProH = "70"

    var description: String {
        switch self {
        case .libre1: "Libre 1"
        case .libre1A2: "Libre 1 A2"
        case .libre2: "Libre 2 EU"
        case .libre2C5: "Libre 2 EU C5"
        case .libre2C6: "Libre 2 Plus EU C6"
        case .libre27F: "Libre 2 Plus EU 7F"
        case .libre27FNonPlus: "Libre 2 EU 7F"
        case .libreUS: "Libre US"
        case .libreUSE6: "Libre US E6"
        case .libreProH: "Libre PRO H"
        }
    }

    /// GlucoDiary is written and tested for Libre 2 Plus EU only.
    var isSupportedByGlucoDiary: Bool {
        self == .libre2C6 || self == .libre27F
    }

    /// The newer 7F Libre 2 sensors advertise their MAC address instead of ABBOTT plus the serial number.
    var usesMacAddressAsBluetoothName: Bool {
        self == .libre27F || self == .libre27FNonPlus
    }

    /// - reads the sensor type from patchInfo and returns the matching Libre type
    /// - if first byte is unknown, then returns nil
    static func type(patchInfo: Data) -> LibreSensorType? {
        let bytes = Array(patchInfo)
        guard let sensorType = bytes.first else { return nil }
        switch sensorType {
        case 0xDF: return .libre1
        case 0xA2: return .libre1A2
        case 0x9D: return .libre2
        case 0xC5: return .libre2C5 // new Libre 2 EU type (May 2023)
        case 0xC6: return .libre2C6 // new Libre 2 Plus EU type (May 2024)
        case 0x7F:
            // The low nibble of the third patch-info byte differentiates the two 7F sensors.
            // 7F 0E 30 01 is Libre 2 and 7F 0E 31 01 is Libre 2 Plus. See:
            // https://github.com/JohanDegraeve/xdripswift/issues/714
            // https://github.com/JohanDegraeve/xdripswift/pull/720
            guard bytes.count >= 3 else { return .libre27F }
            return bytes[2] & 0x0F == 0 ? .libre27FNonPlus : .libre27F
        case 0xE5: return .libreUS
        case 0xE6: return .libreUSE6
        case 0x70: return .libreProH
        default: return nil
        }
    }

    /// maximum sensor age in days, nil if no maximum
    var maxSensorAgeInDays: Double? {
        switch self {
        case .libre1, .libre1A2: 14.5
        case .libre2, .libre2C5, .libre27FNonPlus: 14.5
        case .libre2C6, .libre27F: 15.5
        case .libreUS, .libreUSE6: nil
        case .libreProH: 14
        }
    }
}

/// State of the freestyle libre sensor (FRAM byte 4).
enum LibreSensorState: Equatable {
    case notYetStarted // 0x01 sensor not yet started
    case starting      // 0x02 sensor is in the starting phase
    case ready         // 0x03 sensor is ready, i.e. in normal operation mode
    case expired       // 0x04 sensor is expired
    case shutdown      // 0x05 sensor stops operation
    case failure       // 0x06 sensor has an error
    case unknown

    init(stateByte: UInt8) {
        switch stateByte {
        case 0x01: self = .notYetStarted
        case 0x02: self = .starting
        case 0x03: self = .ready
        case 0x04: self = .expired
        case 0x05: self = .shutdown
        case 0x06: self = .failure
        default: self = .unknown
        }
    }

    var russianDescription: String {
        switch self {
        case .notYetStarted: String(localized: "сенсор ещё не активирован")
        case .starting: String(localized: "сенсор прогревается")
        case .ready: String(localized: "сенсор работает")
        case .expired: String(localized: "срок сенсора истёк")
        case .shutdown: String(localized: "сенсор отключён")
        case .failure: String(localized: "ошибка сенсора")
        case .unknown: String(localized: "состояние сенсора неизвестно")
        }
    }
}
