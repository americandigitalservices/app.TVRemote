import Foundation
import Network
import Darwin

/// Unified LAN discovery for Apple TV (Bonjour/AirPlay), Samsung Tizen (HTTP :8001 / SSDP),
/// Roku (SSDP / HTTP :8060), and Amazon Fire TV (Bonjour `_amzn-wplay._tcp` / HTTPS :8080 / DIAL / ADB :5555).
/// Also scans active ARP neighbors so TVs are found even when routers filter multicast mDNS/SSDP.
final class DeviceDiscovery {
    struct DiscoveredEndpoint: Hashable {
        let name: String
        let host: String
        let platform: TVPlatform
        let model: String
        let os: String
        let deviceId: String
        let companionPort: UInt16
        let airplayPort: UInt16
        let servicePort: UInt16
        let macAddress: String?
        let adbAvailable: Bool
    }

    static func scan(
        knownHosts: [String],
        explicitHosts: [String] = [],
        timeoutSeconds: TimeInterval = 2.5
    ) async -> [DiscoveredEndpoint] {
        var hostsToProbe = Set<String>(explicitHosts)
        let isExplicit = !explicitHosts.isEmpty
        if !isExplicit {
            hostsToProbe.formUnion(knownHosts)
            async let bonjourTask = browseBonjourHosts(timeoutSeconds: timeoutSeconds)
            async let ssdpTask = browseSSDPHosts(timeoutSeconds: min(2.0, timeoutSeconds))
            async let arpTask = readARPNeighborIPs()
            let (bonjourHosts, ssdpHosts, arpHosts) = await (bonjourTask, ssdpTask, arpTask)
            hostsToProbe.formUnion(bonjourHosts)
            hostsToProbe.formUnion(ssdpHosts)
            hostsToProbe.formUnion(arpHosts)
        }

        var results: [DiscoveredEndpoint] = []
        var seenDeviceIds = Set<String>()
        await withTaskGroup(of: [DiscoveredEndpoint].self) { group in
            for host in hostsToProbe {
                group.addTask {
                    await probeHost(host, explicit: isExplicit)
                }
            }
            for await items in group {
                for item in items where !seenDeviceIds.contains(item.deviceId) {
                    seenDeviceIds.insert(item.deviceId)
                    results.append(item)
                }
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Probes a single host across Apple TV, Samsung Tizen, Roku ECP, and Amazon Fire TV concurrently.
    private static func probeHost(_ host: String, explicit: Bool) async -> [DiscoveredEndpoint] {
        let timeout: TimeInterval = explicit ? 2.5 : 1.4
        async let appleTask = probeAppleTV(host: host, timeoutSeconds: timeout)
        async let samsungTask = probeSamsung(host: host, timeoutSeconds: timeout)
        async let rokuTask = probeRoku(host: host, timeoutSeconds: timeout)
        async let fireTask = probeFireTV(host: host, timeoutSeconds: timeout)

        let (apple, samsung, roku, fire) = await (appleTask, samsungTask, rokuTask, fireTask)
        var found: [DiscoveredEndpoint] = []
        if let apple { found.append(apple) }
        if let samsung { found.append(samsung) }
        if let roku { found.append(roku) }
        if let fire { found.append(fire) }
        return found
    }

    private static func probeAppleTV(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await AirPlayMRPClient.probeDeviceInfo(host: host, port: 7000, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        let isAppleTV = info.model.hasPrefix("AppleTV")
        if !isAppleTV {
            let compCheck = TCPConnection(host: host, port: 49153, label: "probe-comp")
            defer { compCheck.close() }
            do {
                try await compCheck.connect(timeoutSeconds: 0.7)
            } catch {
                return nil
            }
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .appleTV,
            model: prettifyAppleTVModel(info.model),
            os: "tvOS \(info.osVersion)",
            deviceId: info.deviceId,
            companionPort: 49153,
            airplayPort: 7000,
            servicePort: 49153,
            macAddress: nil,
            adbAvailable: false
        )
    }

    private static func probeSamsung(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await SamsungTVClient.probeDeviceInfo(host: host, port: 8001, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .samsung,
            model: info.modelName,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.tokenAuthSupport ? 8002 : 8001,
            macAddress: info.wifiMac,
            adbAvailable: false
        )
    }

    private static func probeRoku(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await RokuTVClient.probeDeviceInfo(host: host, port: 8060, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .roku,
            model: info.modelName,
            os: info.softwareVersion,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: 8060,
            macAddress: nil,
            adbAvailable: false
        )
    }

    private static func probeFireTV(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await FireTVClient.probeDeviceInfo(host: host, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .fireTV,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.nativePort,
            macAddress: nil,
            adbAvailable: info.adbAvailable
        )
    }

    private static func prettifyAppleTVModel(_ raw: String) -> String {
        switch raw {
        case "AppleTV14,1": return "Apple TV 4K (3rd gen)"
        case "AppleTV11,1": return "Apple TV 4K (2nd gen)"
        case "AppleTV6,2": return "Apple TV 4K (1st gen)"
        case "AppleTV5,3": return "Apple TV HD"
        default: return raw.hasPrefix("AppleTV") ? "Apple TV (\(raw))" : raw
        }
    }

    /// Reads private IPv4 neighbors from the local ARP cache so TVs on mDNS/SSDP-filtered routers are found automatically.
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

    /// Sends UDP SSDP M-SEARCH probes for Roku ECP, Samsung RemoteControlReceiver, and DIAL/SSDP devices.
    private static func browseSSDPHosts(timeoutSeconds: TimeInterval) async -> Set<String> {
        await Task.detached(priority: .utility) {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return Set<String>() }
            defer { close(fd) }

            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var tv = timeval(tv_sec: 0, tv_usec: 250_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = UInt16(1900).bigEndian
            inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

            let targets = [
                "roku:ecp",
                "urn:samsung.com:device:RemoteControlReceiver:1",
                "urn:dial-multiscreen-org:service:dial:1",
            ]
            for st in targets {
                let req = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(st)\r\n\r\n"
                let bytes = Array(req.utf8)
                bytes.withUnsafeBytes { raw in
                    withUnsafePointer(to: &dest) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            _ = sendto(fd, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }

            var ips = Set<String>()
            var buf = [UInt8](repeating: 0, count: 2048)
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let received = withUnsafeMutablePointer(to: &sender) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                    }
                }
                if received > 0 {
                    var addr = sender.sin_addr
                    var strBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr, &strBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: strBuf)
                        if !ip.hasPrefix("127.") {
                            ips.insert(ip)
                        }
                    }
                }
            }
            return ips
        }.value
    }

    /// Uses NetServiceBrowser for `_airplay._tcp.`, `_companion-link._tcp.`, and `_amzn-wplay._tcp.`.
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
    private let fireTVBrowser = NetServiceBrowser()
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
            self.fireTVBrowser.delegate = self
            self.airplayBrowser.searchForServices(ofType: "_airplay._tcp.", inDomain: "local.")
            self.companionBrowser.searchForServices(ofType: "_companion-link._tcp.", inDomain: "local.")
            self.fireTVBrowser.searchForServices(ofType: "_amzn-wplay._tcp.", inDomain: "local.")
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
        fireTVBrowser.stop()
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
