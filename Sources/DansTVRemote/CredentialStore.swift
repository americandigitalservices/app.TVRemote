import Foundation

/// Persisted metadata for previously discovered/paired TVs so sleeping devices retain
/// their actual brand, name, ports, and Wake-on-LAN MAC address across scans.
struct CachedTVDevice: Codable, Equatable {
    let deviceId: String
    let name: String
    let host: String
    let platform: TVPlatform
    let model: String
    let os: String
    let companionPort: UInt16
    let airplayPort: UInt16
    let servicePort: UInt16
    let macAddress: String?
    let adbAvailable: Bool
}

/// Persisted default (detected network) and user-customized names per `/24` IP block.
struct DeviceGroupMetadata: Codable, Equatable {
    var detectedNetworkNames: [String: String] = [:]
    var customNames: [String: String] = [:]
}

/// Persists paired TV credentials (with owner-only 0600 permissions),
/// discovered host IPs, cached paired device metadata, device group names, and per-device app grid ordering.
final class CredentialStore {
    let configDir: URL
    private let credsFile: URL
    private let hostsFile: URL
    private let devicesFile: URL
    private let appOrderFile: URL
    private let deviceGroupsFile: URL
    private let deviceNamesFile: URL
    private let hiddenDevicesFile: URL
    private let linkedAudioFile: URL

    private(set) var credentialsByDeviceId: [String: StoredDeviceCredentials] = [:]
    private(set) var knownHosts: [String] = []
    private(set) var cachedDevicesById: [String: CachedTVDevice] = [:]
    private(set) var appOrderByDeviceId: [String: [String]] = [:]
    private(set) var groupMetadata = DeviceGroupMetadata()
    private(set) var customDeviceNamesById: [String: String] = [:]
    private(set) var hiddenDeviceIds: Set<String> = []
    private(set) var linkedAudioDeviceIdByTVId: [String: String] = [:]

    init(directory: URL? = nil) {
        let base = directory ?? PlatformStorage.defaultConfigDirectory
        self.configDir = base
        self.credsFile = base.appendingPathComponent("native_credentials.json")
        self.hostsFile = base.appendingPathComponent("known_hosts.json")
        self.devicesFile = base.appendingPathComponent("known_devices.json")
        self.appOrderFile = base.appendingPathComponent("app_order.json")
        self.deviceGroupsFile = base.appendingPathComponent("device_groups.json")
        self.deviceNamesFile = base.appendingPathComponent("device_names.json")
        self.hiddenDevicesFile = base.appendingPathComponent("hidden_devices.json")
        self.linkedAudioFile = base.appendingPathComponent("linked_audio.json")
        load()
    }

    func load() {
        if let data = try? Data(contentsOf: credsFile),
           let decoded = try? JSONDecoder().decode([String: StoredDeviceCredentials].self, from: data) {
            credentialsByDeviceId = decoded
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
            markExcludedFromBackup(credsFile)
        }
        if let data = try? Data(contentsOf: hostsFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            knownHosts = decoded
        }
        if let data = try? Data(contentsOf: devicesFile),
           let decoded = try? JSONDecoder().decode([String: CachedTVDevice].self, from: data) {
            cachedDevicesById = decoded
        }
        if let data = try? Data(contentsOf: appOrderFile),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            appOrderByDeviceId = decoded
        }
        if let data = try? Data(contentsOf: deviceGroupsFile),
           let decoded = try? JSONDecoder().decode(DeviceGroupMetadata.self, from: data) {
            groupMetadata = decoded
        }
        if let data = try? Data(contentsOf: deviceNamesFile),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            customDeviceNamesById = decoded
        }
        if let data = try? Data(contentsOf: hiddenDevicesFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            hiddenDeviceIds = Set(decoded)
        }
        if let data = try? Data(contentsOf: linkedAudioFile),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            linkedAudioDeviceIdByTVId = decoded
        }
    }

    func credentials(for deviceId: String) -> StoredDeviceCredentials? {
        credentialsByDeviceId[deviceId]
    }

    func setCredentials(_ creds: StoredDeviceCredentials, for deviceId: String) {
        credentialsByDeviceId[deviceId] = creds
        saveCredentials()
    }

    func removeCredentials(for deviceId: String) {
        credentialsByDeviceId.removeValue(forKey: deviceId)
        cachedDevicesById.removeValue(forKey: deviceId)
        saveCredentials()
        saveCachedDevices()
    }

    func rememberHost(_ host: String) {
        guard !knownHosts.contains(host) else { return }
        knownHosts.append(host)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(knownHosts) {
            try? data.write(to: hostsFile, options: [.atomic])
        }
    }

    func rememberDevice(_ device: CachedTVDevice) {
        cachedDevicesById[device.deviceId] = device
        rememberHost(device.host)
        saveCachedDevices()
    }

    func cachedPairedDevices() -> [CachedTVDevice] {
        cachedDevicesById.values.filter {
            credentialsByDeviceId[$0.deviceId] != nil && !hiddenDeviceIds.contains($0.deviceId)
        }
    }

    func forgetCachedDevice(_ deviceId: String) {
        guard let removed = cachedDevicesById.removeValue(forKey: deviceId) else { return }
        saveCachedDevices()
        let stillUsed = cachedDevicesById.values.contains { $0.host == removed.host }
        if !stillUsed, let idx = knownHosts.firstIndex(of: removed.host) {
            knownHosts.remove(at: idx)
            try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(knownHosts) {
                try? data.write(to: hostsFile, options: [.atomic])
            }
        }
    }

    func isDeviceHidden(_ deviceId: String) -> Bool {
        hiddenDeviceIds.contains(deviceId)
    }

    func hideDevice(_ deviceId: String) {
        hiddenDeviceIds.insert(deviceId)
        saveHiddenDevices()
    }

    func unhideDevice(_ deviceId: String) {
        guard hiddenDeviceIds.remove(deviceId) != nil else { return }
        saveHiddenDevices()
    }

    func unhideAllDevices() {
        guard !hiddenDeviceIds.isEmpty else { return }
        hiddenDeviceIds.removeAll()
        saveHiddenDevices()
    }

    private func saveHiddenDevices() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Array(hiddenDeviceIds).sorted()) {
            try? data.write(to: hiddenDevicesFile, options: [.atomic])
        }
    }

    private func saveCachedDevices() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cachedDevicesById) {
            try? data.write(to: devicesFile, options: [.atomic])
        }
    }

    func appOrder(for deviceId: String) -> [String]? {
        appOrderByDeviceId[deviceId]
    }

    func setAppOrder(_ order: [String], for deviceId: String) {
        appOrderByDeviceId[deviceId] = order
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(appOrderByDeviceId) {
            try? data.write(to: appOrderFile, options: [.atomic])
        }
    }

    func detectedNetworkName(forSubnet key: String) -> String? {
        groupMetadata.detectedNetworkNames[key]
    }

    func customGroupName(forSubnet key: String) -> String? {
        groupMetadata.customNames[key]
    }

    func recordDetectedNetworkName(_ name: String, forSubnet key: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, key != TVDeviceGroup.otherSubnetKey else { return }
        guard groupMetadata.detectedNetworkNames[key] != trimmed else { return }
        groupMetadata.detectedNetworkNames[key] = trimmed
        saveGroupMetadata()
    }

    func setCustomGroupName(_ name: String?, forSubnet key: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            groupMetadata.customNames.removeValue(forKey: key)
        } else {
            groupMetadata.customNames[key] = trimmed
        }
        saveGroupMetadata()
    }

    private func saveGroupMetadata() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(groupMetadata) {
            try? data.write(to: deviceGroupsFile, options: [.atomic])
        }
    }

    func customDeviceName(for deviceId: String) -> String? {
        customDeviceNamesById[deviceId]
    }

    func linkedAudioDeviceId(for tvDeviceId: String) -> String? {
        linkedAudioDeviceIdByTVId[tvDeviceId]
    }

    func setLinkedAudioDeviceId(_ audioDeviceId: String?, for tvDeviceId: String) {
        if let audioDeviceId, !audioDeviceId.isEmpty {
            linkedAudioDeviceIdByTVId[tvDeviceId] = audioDeviceId
        } else {
            linkedAudioDeviceIdByTVId.removeValue(forKey: tvDeviceId)
        }
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(linkedAudioDeviceIdByTVId) {
            try? data.write(to: linkedAudioFile, options: [.atomic])
        }
    }

    func setCustomDeviceName(_ name: String?, for deviceId: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            customDeviceNamesById.removeValue(forKey: deviceId)
        } else {
            customDeviceNamesById[deviceId] = trimmed
        }
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(customDeviceNamesById) {
            try? data.write(to: deviceNamesFile, options: [.atomic])
        }
    }

    private func saveCredentials() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(credentialsByDeviceId) {
            try? data.write(to: credsFile, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
            markExcludedFromBackup(credsFile)
        }
    }

    private func markExcludedFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }
}
