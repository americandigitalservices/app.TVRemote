import Foundation

// MARK: - Shared iPhone ↔ Apple Watch Sync Models

struct WatchDeviceSummary: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let platformBadge: String
    let symbolName: String
    let isAudioDevice: Bool
    let isConnected: Bool
    let isPaired: Bool
}

struct WatchAppSummary: Codable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct WatchNowPlayingSummary: Codable, Equatable {
    let title: String
    let subtitle: String?
    let appName: String?
    let stateLabel: String
    let isPlaying: Bool
    let isActive: Bool
}

struct WatchRemoteSnapshot: Codable, Equatable {
    let connectedDeviceId: String?
    let connectedDeviceName: String?
    let connectedPlatformBadge: String?
    let linkedAudioName: String?
    let isDemoMode: Bool
    let nowPlaying: WatchNowPlayingSummary?
    let devices: [WatchDeviceSummary]
    let apps: [WatchAppSummary]
    let updatedAt: TimeInterval

    static let empty = WatchRemoteSnapshot(
        connectedDeviceId: nil,
        connectedDeviceName: nil,
        connectedPlatformBadge: nil,
        linkedAudioName: nil,
        isDemoMode: false,
        nowPlaying: nil,
        devices: [],
        apps: [],
        updatedAt: 0
    )

    static let payloadKey = "watchRemoteSnapshotV1"

    func toContextDictionary() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.payloadKey: data]
    }

    static func from(dictionary: [String: Any]) -> WatchRemoteSnapshot? {
        guard let data = dictionary[Self.payloadKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchRemoteSnapshot.self, from: data)
    }
}

struct WatchCommandMessage: Codable, Equatable {
    enum Kind: String, Codable {
        case command
        case mute
        case connect
        case launchApp = "launch_app"
        case scan
        case requestState = "request_state"
    }

    let kind: Kind
    let value: String?

    static let payloadKey = "watchCommandV1"

    init(kind: Kind, value: String? = nil) {
        self.kind = kind
        self.value = value
    }

    func toDictionary() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.payloadKey: data]
    }

    static func from(dictionary: [String: Any]) -> WatchCommandMessage? {
        guard let data = dictionary[Self.payloadKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchCommandMessage.self, from: data)
    }
}

// MARK: - Digital Crown Volume Step Accumulator

/// Converts continuous Digital Crown rotation values into discrete `+1` / `-1` volume steps
/// with jitter suppression and a capped burst limit so fast spins feel tactile and controlled.
struct WatchCrownStepAccumulator {
    let stepThreshold: Double
    private(set) var anchorValue: Double

    init(initialValue: Double = 0, stepThreshold: Double = 1.0) {
        self.anchorValue = initialValue
        self.stepThreshold = max(0.25, stepThreshold)
    }

    mutating func consume(newValue: Double) -> Int {
        let delta = newValue - anchorValue
        let rawSteps = Int((delta / stepThreshold).rounded(.towardZero))
        guard rawSteps != 0 else { return 0 }
        anchorValue += Double(rawSteps) * stepThreshold
        // Clamp burst to ±3 steps per frame to avoid flooding slow IR/AVR volume endpoints
        return max(-3, min(3, rawSteps))
    }

    mutating func reset(to value: Double = 0) {
        anchorValue = value
    }
}
