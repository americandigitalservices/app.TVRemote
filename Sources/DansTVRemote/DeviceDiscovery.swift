import Foundation
import Network

/// Native Bonjour + ARP Neighbor + Unicast IP Apple TV discovery.
/// Works even on routers/Wi-Fi networks where multicast mDNS is filtered or blocked.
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

    /// Scans Bonjour (`_airplay._tcp` + `_companion-link._tcp`), known hosts, and active ARP neighbors.
    static func scan(
        knownHosts: [String],
        explicitHosts: [String] = [],
        timeoutSeconds: TimeInterval = 2.5
    ) async -> [DiscoveredEndpoint] {
        var hostsToProbe = Set<String>(explicitHosts)
        if explicitHosts.isEmpty {
            hostsToProbe.formUnion(knownHosts)
            async let bonjourTask = browseBonjourHosts(timeoutSeconds: timeoutSeconds)
            async let arpTask = readARPNeighborIPs()
            let (bonjourHosts, arpHosts) = await (bonjourTask, arpTask)
            hostsToProbe.formUnion(bonjourHosts)
            hostsToProbe.formUnion(arpHosts)
        }

        var results: [DiscoveredEndpoint] = []
        var seenDeviceIds = Set<String>()
        await withTaskGroup(of: DiscoveredEndpoint?.self) { group in
            for host in hostsToProbe {
                group.addTask {
                    await probeHost(host)
                }
            }
            for await item in group {
                if let item, !seenDeviceIds.contains(item.deviceId) {
                    seenDeviceIds.insert(item.deviceId)
                    results.append(item)
                }
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Reads private IPv4 neighbors from the local ARP cache so devices on mDNS-blocked routers are found automatically.
    private static func readARPNeighborIPs() async -> Set<String> {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
            proc.arguments = ["-an"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let output = String(decoding: data, as: UTF8.self)
                var ips = Set<String>()
                let regex = try NSRegularExpression(pattern: #"\((\d+\.\d+\.\d+\.\d+)\)\s+at\s+([0-9a-fA-F:]+)"#)
                let ns = output as NSString
                for match in regex.matches(in: output, range: NSRange(location: 0, length: ns.length)) {
                    let ip = ns.substring(with: match.range(at: 1))
                    let mac = ns.substring(with: match.range(at: 2)).lowercased()
                    // Skip broadcast/multicast/incomplete entries
                    guard mac != "ff:ff:ff:ff:ff:ff", !ip.hasSuffix(".255"), !ip.hasSuffix(".0"), !ip.hasPrefix("224."), !ip.hasPrefix("239."), !ip.hasPrefix("169.254.") else {
                        continue
                    }
                    if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        ips.insert(ip)
                    }
                }
                return ips
            } catch {
                return Set<String>()
            }
        }.value
    }

    private static func probeHost(_ host: String) async -> DiscoveredEndpoint? {
        // Probe AirPlay /info (port 7000) to verify it's an Apple TV and read real name/model/OS/deviceID
        if let info = await AirPlayMRPClient.probeDeviceInfo(host: host, port: 7000, timeoutSeconds: 1.5) {
            // Filter out non-AppleTV AirPlay receivers (e.g. Macs, Sonos, HomePods) unless Companion 49153 is also open
            let isAppleTV = info.model.hasPrefix("AppleTV")
            if !isAppleTV {
                let compCheck = TCPConnection(host: host, port: 49153, label: "probe-comp")
                defer { compCheck.close() }
                do {
                    try await compCheck.connect(timeoutSeconds: 0.8)
                } catch {
                    return nil
                }
            }
            return DiscoveredEndpoint(
                name: info.name,
                host: host,
                model: prettifyModel(info.model),
                os: "tvOS \(info.osVersion)",
                deviceId: info.deviceId,
                companionPort: 49153,
                airplayPort: 7000
            )
        }
        return nil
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

    /// Uses NetServiceBrowser for both `_airplay._tcp.` and `_companion-link._tcp.` simultaneously.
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
    private let airplayBrowser = NetServiceBrowser()
    private let companionBrowser = NetServiceBrowser()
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
            self.airplayBrowser.delegate = self
            self.companionBrowser.delegate = self
            self.airplayBrowser.searchForServices(ofType: "_airplay._tcp.", inDomain: "local.")
            self.companionBrowser.searchForServices(ofType: "_companion-link._tcp.", inDomain: "local.")
            DispatchQueue.main.asyncAfter(deadline: .now() + self.timeout) {
                self.finish()
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        airplayBrowser.stop()
        companionBrowser.stop()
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
