import Foundation
import Network

/// Native Bonjour (NWBrowser) + Unicast IP Apple TV discovery.
final class DeviceDiscovery {
    struct DiscoveredEndpoint: Hashable {
        let name: String
        let host: String
        let model: String
        let os: String
        let deviceId: String
        let companionPort: UInt16
        let airplayPort: UInt16
    }

    /// Scans both local Bonjour (`_airplay._tcp` / `_companion-link._tcp`) and known/explicit unicast IPs.
    static func scan(knownHosts: [String], explicitHosts: [String] = [], timeoutSeconds: TimeInterval = 2.5) async -> [DiscoveredEndpoint] {
        var hostsToProbe = Set<String>(explicitHosts)
        if explicitHosts.isEmpty {
            hostsToProbe.formUnion(knownHosts)
            let bonjourHosts = await browseBonjourHosts(timeoutSeconds: timeoutSeconds)
            hostsToProbe.formUnion(bonjourHosts)
        }

        var results: [DiscoveredEndpoint] = []
        await withTaskGroup(of: DiscoveredEndpoint?.self) { group in
            for host in hostsToProbe {
                group.addTask {
                    await probeHost(host)
                }
            }
            for await item in group {
                if let item { results.append(item) }
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func probeHost(_ host: String) async -> DiscoveredEndpoint? {
        // Probe AirPlay /info (port 7000) to get real name, model, OS, and deviceID
        if let info = await AirPlayMRPClient.probeDeviceInfo(host: host, port: 7000) {
            let prettyModel = prettifyModel(info.model)
            return DiscoveredEndpoint(
                name: info.name,
                host: host,
                model: prettyModel,
                os: "tvOS \(info.osVersion)",
                deviceId: info.deviceId,
                companionPort: 49153,
                airplayPort: 7000
            )
        }

        // Fallback: check if Companion port 49153 is open directly
        let conn = TCPConnection(host: host, port: 49153, label: "probe")
        defer { conn.close() }
        do {
            try await conn.connect(timeoutSeconds: 2.0)
            return DiscoveredEndpoint(
                name: "Apple TV (\(host))",
                host: host,
                model: "Apple TV",
                os: "tvOS",
                deviceId: host,
                companionPort: 49153,
                airplayPort: 7000
            )
        } catch {
            return nil
        }
    }

    private static func prettifyModel(_ raw: String) -> String {
        switch raw {
        case "AppleTV14,1": return "Apple TV 4K (3rd gen)"
        case "AppleTV11,1": return "Apple TV 4K (2nd gen)"
        case "AppleTV6,2": return "Apple TV 4K (1st gen)"
        case "AppleTV5,3": return "Apple TV HD"
        default: return raw.hasPrefix("AppleTV") ? "Apple TV (\(raw))" : raw
        }
    }

    /// Uses NetServiceBrowser / NWBrowser to discover `_airplay._tcp.` services and resolve IPv4 addresses.
    private static func browseBonjourHosts(timeoutSeconds: TimeInterval) async -> Set<String> {
        await withCheckedContinuation { cont in
            let resolver = BonjourResolver(timeout: timeoutSeconds) { hosts in
                cont.resume(returning: hosts)
            }
            resolver.start()
        }
    }
}

private final class BonjourResolver: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var resolvedHosts = Set<String>()
    private let timeout: TimeInterval
    private let completion: (Set<String>) -> Void
    private var finished = false

    init(timeout: TimeInterval, completion: @escaping (Set<String>) -> Void) {
        self.timeout = timeout
        self.completion = completion
    }

    func start() {
        DispatchQueue.main.async {
            self.browser.delegate = self
            self.browser.searchForServices(ofType: "_airplay._tcp.", inDomain: "local.")
            DispatchQueue.main.asyncAfter(deadline: .now() + self.timeout) {
                self.finish()
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser.stop()
        services.forEach { $0.stop() }
        completion(resolvedHosts)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        services.append(service)
        service.resolve(withTimeout: 2.0)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let addresses = sender.addresses else { return }
        for addrData in addresses {
            addrData.withUnsafeBytes { raw in
                guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                if sa.pointee.sa_family == UInt8(AF_INET) {
                    let sin = raw.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee
                    var addr = sin.sin_addr
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buf)
                        if !ip.hasPrefix("127.") {
                            resolvedHosts.insert(ip)
                        }
                    }
                }
            }
        }
    }
}
