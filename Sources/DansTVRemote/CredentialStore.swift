import Foundation

/// Persists paired Apple TV credentials (with owner-only 0600 permissions),
/// discovered host IPs, and per-device app grid ordering under `~/.config/apple-tv-remote`.
final class CredentialStore {
    let configDir: URL
    private let credsFile: URL
    private let hostsFile: URL
    private let appOrderFile: URL

    private(set) var credentialsByDeviceId: [String: StoredDeviceCredentials] = [:]
    private(set) var knownHosts: [String] = []
    private(set) var appOrderByDeviceId: [String: [String]] = [:]

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/apple-tv-remote", isDirectory: true)
        self.configDir = base
        self.credsFile = base.appendingPathComponent("native_credentials.json")
        self.hostsFile = base.appendingPathComponent("known_hosts.json")
        self.appOrderFile = base.appendingPathComponent("app_order.json")
        load()
    }

    func load() {
        if let data = try? Data(contentsOf: credsFile),
           let decoded = try? JSONDecoder().decode([String: StoredDeviceCredentials].self, from: data) {
            credentialsByDeviceId = decoded
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
        }
        if let data = try? Data(contentsOf: hostsFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            knownHosts = decoded
        }
        if let data = try? Data(contentsOf: appOrderFile),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            appOrderByDeviceId = decoded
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
        saveCredentials()
    }

    func rememberHost(_ host: String) {
        guard !knownHosts.contains(host) else { return }
        knownHosts.append(host)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(knownHosts) {
            try? data.write(to: hostsFile, options: [.atomic])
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

    private func saveCredentials() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(credentialsByDeviceId) {
            try? data.write(to: credsFile, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
        }
    }
}
