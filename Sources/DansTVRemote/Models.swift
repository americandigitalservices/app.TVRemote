import Foundation

enum TVPlatform: String, Codable, CaseIterable, Hashable {
    case appleTV
    case samsung
    case roku
    case fireTV
    case lg
    case androidTV
    case vizio
    case sony
    case hisense
    case philips
    case panasonic
    case vestel
    case sharp

    var displayName: String {
        switch self {
        case .appleTV: return "Apple TV"
        case .samsung: return "Samsung TV"
        case .roku: return "Roku"
        case .fireTV: return "Fire TV"
        case .lg: return "LG webOS TV"
        case .androidTV: return "Android / Google TV"
        case .vizio: return "Vizio SmartCast"
        case .sony: return "Sony Bravia"
        case .hisense: return "Hisense VIDAA"
        case .philips: return "Philips TV"
        case .panasonic: return "Panasonic VIERA"
        case .vestel: return "Vestel Smart TV"
        case .sharp: return "Sharp Aquos"
        }
    }

    var shortBadge: String {
        switch self {
        case .appleTV: return "Apple TV"
        case .samsung: return "Samsung"
        case .roku: return "Roku"
        case .fireTV: return "Fire TV"
        case .lg: return "LG"
        case .androidTV: return "Google TV"
        case .vizio: return "Vizio"
        case .sony: return "Sony"
        case .hisense: return "Hisense"
        case .philips: return "Philips"
        case .panasonic: return "Panasonic"
        case .vestel: return "Vestel"
        case .sharp: return "Sharp"
        }
    }

    var symbolName: String {
        switch self {
        case .appleTV: return "appletv.fill"
        case .samsung: return "tv.fill"
        case .roku: return "play.tv.fill"
        case .fireTV: return "flame.fill"
        case .lg: return "sparkles.tv.fill"
        case .androidTV: return "display"
        case .vizio: return "tv.and.mediabox.fill"
        case .sony: return "tv.inset.filled"
        case .hisense: return "tv.fill"
        case .philips: return "sparkles.tv"
        case .panasonic: return "tv.and.mediabox"
        case .vestel: return "tv"
        case .sharp: return "tv.fill"
        }
    }
}

struct TVCapabilities: OptionSet, Equatable {
    let rawValue: Int

    static let nowPlaying       = TVCapabilities(rawValue: 1 << 0)
    static let scrubbing        = TVCapabilities(rawValue: 1 << 1)
    static let apps             = TVCapabilities(rawValue: 1 << 2)
    static let liveKeyboard     = TVCapabilities(rawValue: 1 << 3)
    static let touchpad         = TVCapabilities(rawValue: 1 << 4)
    static let inputSource      = TVCapabilities(rawValue: 1 << 5)
    static let wakeOnLAN        = TVCapabilities(rawValue: 1 << 6)
    static let extendedControls = TVCapabilities(rawValue: 1 << 7)
    static let numberPad        = TVCapabilities(rawValue: 1 << 8)
    static let colorButtons     = TVCapabilities(rawValue: 1 << 9)
    static let hdmiInputs       = TVCapabilities(rawValue: 1 << 10)
    static let channelControls  = TVCapabilities(rawValue: 1 << 11)
}

struct TVDevice: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    let address: String
    var platform: TVPlatform = .appleTV
    var model: String
    var os: String
    var companionPort: UInt16 = 49153
    var airplayPort: UInt16 = 7000
    var servicePort: UInt16 = 0
    var macAddress: String? = nil
    var companionPaired: Bool = false
    var airplayPaired: Bool = false
    var samsungTokenSaved: Bool = false
    var fireTVTokenSaved: Bool = false
    var lgClientKeySaved: Bool = false
    var androidTVPaired: Bool = false
    var vizioTokenSaved: Bool = false
    var sonyPaired: Bool = false
    var hisensePaired: Bool = false
    var philipsPaired: Bool = false
    var panasonicPaired: Bool = false
    var sharpPaired: Bool = false
    var adbAvailable: Bool = false
    var fireTVUseADB: Bool = false
    var connected: Bool = false

    /// Whether the device can connect immediately without a pairing prompt.
    var paired: Bool {
        switch platform {
        case .appleTV:
            return companionPaired
        case .roku:
            return true
        case .samsung:
            return samsungTokenSaved
        case .fireTV:
            return fireTVUseADB ? true : fireTVTokenSaved
        case .lg:
            return lgClientKeySaved
        case .androidTV:
            return fireTVUseADB ? true : androidTVPaired
        case .vizio:
            return vizioTokenSaved
        case .sony:
            return sonyPaired
        case .hisense:
            return hisensePaired
        case .philips:
            return servicePort == 1925 ? true : philipsPaired
        case .panasonic:
            return os.contains("PIN") ? panasonicPaired : true
        case .vestel:
            return true
        case .sharp:
            return os.contains("Login") ? sharpPaired : true
        }
    }

    var capabilities: TVCapabilities {
        switch platform {
        case .appleTV:
            return [.nowPlaying, .scrubbing, .apps, .liveKeyboard, .touchpad]
        case .samsung:
            var caps: TVCapabilities = [.apps, .liveKeyboard, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons, .hdmiInputs]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .roku:
            return [.nowPlaying, .apps, .liveKeyboard, .inputSource, .extendedControls, .channelControls, .hdmiInputs]
        case .fireTV:
            var caps: TVCapabilities = fireTVUseADB
                ? [.nowPlaying, .apps, .liveKeyboard, .inputSource, .extendedControls, .channelControls, .numberPad]
                : [.apps, .liveKeyboard, .extendedControls]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .androidTV:
            var caps: TVCapabilities = [.apps, .liveKeyboard, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if fireTVUseADB { caps.insert(.nowPlaying) }
            return caps
        case .lg:
            var caps: TVCapabilities = [.apps, .liveKeyboard, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .vizio:
            return [.apps, .inputSource, .extendedControls, .channelControls]
        case .sony:
            var caps: TVCapabilities = [.apps, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons, .hdmiInputs]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .hisense:
            var caps: TVCapabilities = [.apps, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .philips:
            var caps: TVCapabilities = [.apps, .inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .panasonic:
            var caps: TVCapabilities = [.inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .vestel:
            var caps: TVCapabilities = [.inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons]
            if macAddress != nil { caps.insert(.wakeOnLAN) }
            return caps
        case .sharp:
            return [.inputSource, .extendedControls, .channelControls, .numberPad, .colorButtons, .hdmiInputs]
        }
    }
}

typealias AppleTVDevice = TVDevice

struct TVApp: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    var iconURL: String? = nil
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
    var platform: TVPlatform?
    var samsungToken: String?
    var samsungMac: String?
    var fireTVClientToken: String?
    var fireTVUseADB: Bool?
    var fireTVMac: String?
    var lgClientKey: String?
    var lgMac: String?
    var androidTVPaired: Bool?
    var vizioAuthToken: String?
    var sonyCookie: String?
    var sonyPSK: String?
    var sonyMac: String?
    var hisenseClientId: String?
    var hisenseMac: String?
    var philipsUsername: String?
    var philipsPassword: String?
    var philipsMac: String?
    var panasonicAppId: String?
    var panasonicEncKey: String?
    var panasonicMac: String?
    var vestelMac: String?
    var sharpUsername: String?
    var sharpPassword: String?
}
