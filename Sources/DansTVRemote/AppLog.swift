import Foundation
import os

enum AppLog {
    private static let subsystem = "com.americandigitalservices.DansTVRemote"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let discovery = Logger(subsystem: subsystem, category: "discovery")
    static let companion = Logger(subsystem: subsystem, category: "companion")
    static let airplay = Logger(subsystem: subsystem, category: "airplay")
    static let samsung = Logger(subsystem: subsystem, category: "samsung")
    static let roku = Logger(subsystem: subsystem, category: "roku")
    static let firetv = Logger(subsystem: subsystem, category: "firetv")
    static let lg = Logger(subsystem: subsystem, category: "lg")
    static let androidtv = Logger(subsystem: subsystem, category: "androidtv")
    static let vizio = Logger(subsystem: subsystem, category: "vizio")
    static let sony = Logger(subsystem: subsystem, category: "sony")
    static let hisense = Logger(subsystem: subsystem, category: "hisense")
    static let philips = Logger(subsystem: subsystem, category: "philips")
    static let panasonic = Logger(subsystem: subsystem, category: "panasonic")
    static let vestel = Logger(subsystem: subsystem, category: "vestel")
    static let sharp = Logger(subsystem: subsystem, category: "sharp")
    static let icons = Logger(subsystem: subsystem, category: "icons")
}

/// Provides a stable per-Mac locally-administered MAC address so multiple Macs
/// running DansTVRemote on the same LAN do not collide on hardcoded identifiers.
enum DeviceIdentity {
    private static let macKey = "localVirtualMACAddress"

    static let localMAC: String = {
        if let existing = UserDefaults.standard.string(forKey: macKey), !existing.isEmpty {
            return existing
        }
        var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
        // Set locally-administered bit (bit 1) and clear multicast bit (bit 0)
        bytes[0] = (bytes[0] | 0x02) & 0xFE
        let mac = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        UserDefaults.standard.set(mac, forKey: macKey)
        return mac
    }()
}
