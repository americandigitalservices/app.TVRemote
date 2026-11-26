import Foundation

struct AppleTVDevice: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    let address: String
    var model: String
    var os: String
    var companionPort: UInt16
    var airplayPort: UInt16
    var companionPaired: Bool
    var airplayPaired: Bool
    var connected: Bool

    var paired: Bool { companionPaired }
}

struct TVApp: Identifiable, Codable, Equatable {
    let id: String
    let name: String
}

struct NowPlayingInfo: Codable, Equatable {
    let connected: Bool
    let title: String?
    let artist: String?
    let album: String?
    let mediaType: String?
    let deviceState: String?
    let position: Int?
    let totalTime: Int?
    let appName: String?
    let appId: String?
    let artworkBase64: String?
    let error: String?
}

struct StoredDeviceCredentials: Codable {
    var companion: HAPCredentials?
    var airplay: HAPCredentials?
}
