//
//  FreestyleLibreSensor.swift
//  LibreMonitor
//
//  Created by Uwe Petersen on 01.04.18.
//  Copyright © 2018 Uwe Petersen. All rights reserved.
//
//  Ported to GlucoDiary from xDrip4iOS (GPL-3.0),
//  https://github.com/JohanDegraeve/xdripswift, file
//  xDrip/BluetoothTransmitter/CGM/Libre/Utilities/LibreSensorSerialNumber.swift at commit f7447f1.
//  Changes: reduced to the serial number derivation.
//

import Foundation

enum LibreSensorSerialNumber {

    private static let lookupTable = ["0","1","2","3","4","5","6","7","8","9","A","C","D","E","F","G","H","J","K","L","M","N","P","Q","R","T","U","V","W","X","Y","Z"]

    /// The serial number of the sensor can be derived from its uid.
    ///
    /// The numbers an letters of the serial number are coded a compressed scheme that uses only 32 numbers and letters,
    /// by omitting the letters B, I, O and S. This information is stored in consecutive units of five bits.
    /// Example: uid 75 ce 86 00 00 a0 07 e0 gives "0M00009DHCR" (Libre 1);
    /// Libre 2 sensors start with "3".
    static func serialNumber(uid: Data, type: LibreSensorType?) -> String? {
        guard uid.count == 8 else { return nil }

        let bytes = Array(uid.reversed().suffix(6))

        var fiveBitsArray = [UInt8]() // Mask later with 0x1F to use only five bits
        fiveBitsArray.append( bytes[0] >> 3 )
        fiveBitsArray.append( bytes[0] << 2 + bytes[1] >> 6 )
        fiveBitsArray.append( bytes[1] >> 1 )
        fiveBitsArray.append( bytes[1] << 4 + bytes[2] >> 4 )
        fiveBitsArray.append( bytes[2] << 1 + bytes[3] >> 7 )
        fiveBitsArray.append( bytes[3] >> 2 )
        fiveBitsArray.append( bytes[3] << 3 + bytes[4] >> 5 )
        fiveBitsArray.append( bytes[4] )
        fiveBitsArray.append( bytes[5] >> 3 )
        fiveBitsArray.append( bytes[5] << 2 )

        let first: String
        switch type {
        case .libreProH: first = "1"
        case .libre2, .libre2C5, .libre2C6, .libre27F, .libre27FNonPlus: first = "3"
        default: first = "0"
        }

        return fiveBitsArray.reduce(first) { $0 + lookupTable[Int(0x1F & $1)] }
    }
}
