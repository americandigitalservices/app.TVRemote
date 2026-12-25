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
    // AV Receivers & Soundbars
    case denonMarantz
    case yamaha
    case sonos
    case onkyoPioneer
    case samsungSoundbar
    case lgSoundbar

    var isAudioDevice: Bool {
        switch self {
        case .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            return true
        default:
            return false
        }
    }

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
        case .denonMarantz: return "Denon / Marantz AVR"
        case .yamaha: return "Yamaha MusicCast"
        case .sonos: return "Sonos"
        case .onkyoPioneer: return "Onkyo / Pioneer AVR"
        case .samsungSoundbar: return "Samsung Soundbar"
        case .lgSoundbar: return "LG Soundbar"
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
        case .denonMarantz: return "Denon/Marantz"
        case .yamaha: return "Yamaha"
        case .sonos: return "Sonos"
        case .onkyoPioneer: return "Onkyo/Pioneer"
        case .samsungSoundbar: return "Samsung Audio"
        case .lgSoundbar: return "LG Audio"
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
        case .denonMarantz, .onkyoPioneer: return "hifispeaker.2.fill"
        case .yamaha: return "hifispeaker.fill"
        case .sonos: return "homepod.fill"
        case .samsungSoundbar, .lgSoundbar: return "speaker.wave.3.fill"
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
    var discoveredName: String? = nil
    var isCustomName: Bool = false
    let address: String
    var platform: TVPlatform = .appleTV

    /// Original name reported by the TV during discovery (falls back to `name` if not separately recorded).
    var originalName: String {
        discoveredName ?? name
    }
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
        case .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            return true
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
        case .denonMarantz, .yamaha, .onkyoPioneer:
            return [.inputSource, .extendedControls, .hdmiInputs]
        case .sonos:
            return [.nowPlaying, .inputSource, .extendedControls]
        case .samsungSoundbar, .lgSoundbar:
            return [.inputSource, .extendedControls, .hdmiInputs]
        }
    }
}

typealias AppleTVDevice = TVDevice

struct TVDeviceGroup: Identifiable, Equatable {
    static let otherSubnetKey = "other"

    /// Canonical `/24` IPv4 subnet prefix (e.g. `"192.168.1"`), or `"other"` for non-IPv4 addresses.
    let id: String
    /// Human-readable IP block CIDR label (e.g. `"192.168.1.x"` or `"Other"`).
    let subnetLabel: String
    /// Effective display name (user custom name if set, else default network/subnet name).
    let name: String
    /// Default name derived from the discovered network name or IP block.
    let defaultName: String
    /// True when the user has overridden the group name.
    let isCustomName: Bool
    /// True when this IP block matches one of the host's currently active LAN subnets.
    let isCurrentNetwork: Bool
    let devices: [TVDevice]

    /// Extracts the `/24` IPv4 prefix (first 3 octets, e.g. `"192.168.1"`) from an address string.
    static func subnetKey(forAddress address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return otherSubnetKey }
        for part in parts {
            guard let octet = Int(part), (0...255).contains(octet) else {
                return otherSubnetKey
            }
        }
        return "\(parts[0]).\(parts[1]).\(parts[2])"
    }

    static func subnetDisplayLabel(forKey key: String) -> String {
        key == otherSubnetKey ? "Other" : "\(key).x"
    }

    static func fallbackGroupName(forKey key: String) -> String {
        key == otherSubnetKey ? "Other Devices" : "\(key).x Network"
    }

    static func groupDevices(
        _ devices: [TVDevice],
        activeSubnets: Set<String>,
        customNames: [String: String],
        detectedNetworkNames: [String: String]
    ) -> [TVDeviceGroup] {
        var buckets: [String: [TVDevice]] = [:]
        for device in devices {
            let key = subnetKey(forAddress: device.address)
            buckets[key, default: []].append(device)
        }

        let groups: [TVDeviceGroup] = buckets.map { key, items in
            let sortedItems = items.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            let detected = detectedNetworkNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultName = (detected?.isEmpty == false) ? detected! : fallbackGroupName(forKey: key)
            let custom = customNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasCustom = (custom?.isEmpty == false)
            return TVDeviceGroup(
                id: key,
                subnetLabel: subnetDisplayLabel(forKey: key),
                name: hasCustom ? custom! : defaultName,
                defaultName: defaultName,
                isCustomName: hasCustom,
                isCurrentNetwork: activeSubnets.contains(key),
                devices: sortedItems
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.isCurrentNetwork != rhs.isCurrentNetwork {
                return lhs.isCurrentNetwork
            }
            if (lhs.id == otherSubnetKey) != (rhs.id == otherSubnetKey) {
                return lhs.id != otherSubnetKey
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }
    }
}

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
