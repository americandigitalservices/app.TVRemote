import Foundation
import Network
import Darwin

/// Unified LAN discovery for Apple TV, Samsung Tizen, LG webOS, Roku, Amazon Fire TV,
/// Android/Google TV, Vizio SmartCast, and Sony Bravia.
///
/// Uses a fast non-blocking POSIX `poll()` pass to record which TV ports are actually open
/// on each candidate IP before issuing protocol-specific HTTP/TLS probes — avoiding `URLSession`
/// storms on non-TV devices (cameras, printers, routers) and staying well within macOS FD limits.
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

    private static let sweepPorts: [UInt16] = [8001, 7000, 8060, 3001, 3000, 6466, 7345, 8080, 5555]
    private static let explicitExtraPorts: [UInt16] = [80, 9000, 60000, 8008]

    static func scan(
        knownHosts: [String],
        explicitHosts: [String] = [],
        timeoutSeconds: TimeInterval = 2.5
    ) async -> [DiscoveredEndpoint] {
        let isExplicit = !explicitHosts.isEmpty
        var openPortsByHost: [String: Set<UInt16>] = [:]
        var ssdpLocations: [String: Set<String>] = [:]

        if isExplicit {
            let ports = sweepPorts + explicitExtraPorts
            openPortsByHost = await probeOpenPorts(hosts: Set(explicitHosts), ports: ports, timeoutMs: 800)
            // Ensure explicitly entered hosts still get probed even if a slow Wi-Fi TV missed the port check
            for h in explicitHosts where openPortsByHost[h] == nil {
                openPortsByHost[h] = Set(ports)
            }
        } else {
            async let bonjourTask = browseBonjourHosts(timeoutSeconds: timeoutSeconds)
            async let ssdpTask = browseSSDPHosts(timeoutSeconds: min(2.0, timeoutSeconds))
            async let arpTask = readARPNeighborIPs()
            async let subnetTask = sweepLocalSubnetsForTVPorts()
            let (bonjourHosts, ssdpResult, arpHosts, subnetOpenPorts) = await (bonjourTask, ssdpTask, arpTask, subnetTask)

            openPortsByHost = subnetOpenPorts
            ssdpLocations = ssdpResult.locationsByHost

            // Also run a fast targeted port check (including Sony :80 and Vizio :9000) on known/Bonjour/SSDP/ARP hosts
            var priorityHosts = Set<String>(knownHosts)
            priorityHosts.formUnion(bonjourHosts)
            priorityHosts.formUnion(ssdpResult.hosts)
            priorityHosts.formUnion(arpHosts)
            let extraOpen = await probeOpenPorts(
                hosts: priorityHosts,
                ports: sweepPorts + [80, 9000, 60000],
                timeoutMs: 550
            )
            for (ip, ports) in extraOpen {
                openPortsByHost[ip, default: []].formUnion(ports)
            }
            // Also keep any SSDP hosts that advertised a LOCATION URL
            for ip in ssdpResult.locationsByHost.keys where openPortsByHost[ip] == nil {
                openPortsByHost[ip] = []
            }

            AppLog.discovery.info("Discovery candidates with open TV ports: \(openPortsByHost.count) host(s) (sweep=\(subnetOpenPorts.count), priority=\(priorityHosts.count))")
        }

        var results: [DiscoveredEndpoint] = []
        var seenDeviceIds = Set<String>()
        await withTaskGroup(of: [DiscoveredEndpoint].self) { group in
            for (host, ports) in openPortsByHost {
                let locs = ssdpLocations[host] ?? []
                group.addTask {
                    await probeHost(host, openPorts: ports, ssdpLocations: locs, explicit: isExplicit)
                }
            }
            for await items in group {
                for item in items where !seenDeviceIds.contains(item.deviceId) {
                    seenDeviceIds.insert(item.deviceId)
                    results.append(item)
                }
            }
        }
        AppLog.discovery.info("Discovery finished: found \(results.count) TV(s)")
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Probes ONLY the protocols whose ports actually answered on `host`.
    private static func probeHost(
        _ host: String,
        openPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        explicit: Bool
    ) async -> [DiscoveredEndpoint] {
        let timeout: TimeInterval = explicit ? 2.5 : 1.8
        let checkApple = openPorts.contains(7000)
        let checkSamsung = openPorts.contains(8001)
        let checkRoku = openPorts.contains(8060)
        let checkLG = openPorts.contains(3001) || openPorts.contains(3000) || !ssdpLocations.isEmpty
        let checkVizio = openPorts.contains(7345) || openPorts.contains(9000)
        let checkSony = openPorts.contains(80)
        let checkAndroid = openPorts.contains(6466)

        async let appleTask: DiscoveredEndpoint? = checkApple ? probeAppleTV(host: host, timeoutSeconds: timeout) : nil
        async let samsungTask: DiscoveredEndpoint? = checkSamsung ? probeSamsung(host: host, timeoutSeconds: timeout) : nil
        async let rokuTask: DiscoveredEndpoint? = checkRoku ? probeRoku(host: host, timeoutSeconds: timeout) : nil
        async let lgTask: DiscoveredEndpoint? = checkLG ? probeLG(host: host, openPorts: openPorts, ssdpLocations: ssdpLocations, timeoutSeconds: timeout) : nil
        async let vizioTask: DiscoveredEndpoint? = checkVizio ? probeVizio(host: host, timeoutSeconds: timeout) : nil
        async let sonyTask: DiscoveredEndpoint? = checkSony ? probeSony(host: host, timeoutSeconds: timeout) : nil
        async let androidTask: DiscoveredEndpoint? = checkAndroid ? probeAndroidTV(host: host, timeoutSeconds: timeout) : nil

        let (apple, samsung, roku, lg, vizio, sony, android) = await (
            appleTask, samsungTask, rokuTask, lgTask, vizioTask, sonyTask, androidTask
        )

        var found: [DiscoveredEndpoint] = []
        if let apple { found.append(apple) }
        if let samsung { found.append(samsung) }
        if let roku { found.append(roku) }
        if let lg { found.append(lg) }
        if let vizio { found.append(vizio) }
        if let sony {
            found.append(sony)
        } else if let android {
            found.append(android)
        }

        // Only probe Fire TV if this IP wasn't already identified as another TV brand AND a Fire TV port is open
        let checkFire = openPorts.contains(8080) || openPorts.contains(5555) || openPorts.contains(60000)
        if found.isEmpty && checkFire {
            if let fire = await probeFireTV(host: host, ssdpLocations: ssdpLocations, timeoutSeconds: timeout) {
                found.append(fire)
            }
        }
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

    private static func probeLG(
        host: String,
        openPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        for loc in ssdpLocations {
            guard let url = URL(string: loc) else { continue }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeoutSeconds
            let sess = URLSession(configuration: config)
            defer { sess.invalidateAndCancel() }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if let info = LGTVClient.parseSSDPDescriptionXML(text, host: host) {
                    return DiscoveredEndpoint(
                        name: info.name,
                        host: host,
                        platform: .lg,
                        model: info.modelName,
                        os: info.os,
                        deviceId: info.id,
                        companionPort: 0,
                        airplayPort: 0,
                        servicePort: openPorts.contains(3001) ? 3001 : (openPorts.contains(3000) ? 3000 : info.port),
                        macAddress: info.macAddress,
                        adbAvailable: false
                    )
                }
            }
        }
        if openPorts.contains(3001) || openPorts.contains(3000) {
            let port: UInt16 = openPorts.contains(3001) ? 3001 : 3000
            return DiscoveredEndpoint(
                name: "LG TV (\(host))",
                host: host,
                platform: .lg,
                model: "LG webOS TV",
                os: "webOS",
                deviceId: "lg-\(host)",
                companionPort: 0,
                airplayPort: 0,
                servicePort: port,
                macAddress: nil,
                adbAvailable: false
            )
        }
        return nil
    }

    private static func probeAndroidTV(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await AndroidTVClient.probeDeviceInfo(host: host, timeoutSeconds: min(1.2, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .androidTV,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.remotePort,
            macAddress: nil,
            adbAvailable: info.adbAvailable
        )
    }

    private static func probeVizio(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await VizioTVClient.probeDeviceInfo(host: host, timeoutSeconds: min(1.4, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .vizio,
            model: info.modelName,
            os: "SmartCast",
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: nil,
            adbAvailable: false
        )
    }

    private static func probeSony(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await SonyBraviaClient.probeDeviceInfo(host: host, port: 80, timeoutSeconds: min(1.4, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .sony,
            model: info.model,
            os: "Bravia",
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: 80,
            macAddress: info.macAddress,
            adbAvailable: false
        )
    }

    private static func probeFireTV(
        host: String,
        ssdpLocations: Set<String>,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        if let info = await FireTVClient.probeDeviceInfo(host: host, timeoutSeconds: timeoutSeconds) {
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
        for loc in ssdpLocations {
            guard let url = URL(string: loc) else { continue }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeoutSeconds
            let sess = URLSession(configuration: config)
            defer { sess.invalidateAndCancel() }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if text.localizedCaseInsensitiveContains("Amazon") || text.localizedCaseInsensitiveContains("Fire TV") || text.localizedCaseInsensitiveContains("AFT") {
                    let adbOpen = await ADBClient.probePort(host: host, port: 5555, timeoutSeconds: 0.7)
                    let name = extractXMLTag("friendlyName", from: text) ?? "Fire TV"
                    let model = extractXMLTag("modelName", from: text) ?? "Amazon Fire TV"
                    let udn = extractXMLTag("UDN", from: text) ?? "firetv-\(host)"
                    return DiscoveredEndpoint(
                        name: name,
                        host: host,
                        platform: .fireTV,
                        model: model,
                        os: "Fire OS",
                        deviceId: udn,
                        companionPort: 0,
                        airplayPort: 0,
                        servicePort: 8080,
                        macAddress: nil,
                        adbAvailable: adbOpen
                    )
                }
            }
        }
        return nil
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>"),
              let endRange = xml.range(of: "</\(tag)>", range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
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

    // MARK: - Fast Batched Non-Blocking POSIX TCP Port Scanner

    private static func sweepLocalSubnetsForTVPorts() async -> [String: Set<UInt16>] {
        let prefixes = localPrivateSubnetPrefixes()
        guard !prefixes.isEmpty else { return [:] }
        var hosts = Set<String>()
        hosts.reserveCapacity(prefixes.count * 254)
        for prefix in prefixes {
            for hostNum in 1...254 {
                hosts.insert("\(prefix).\(hostNum)")
            }
        }
        return await probeOpenPorts(hosts: hosts, ports: sweepPorts, timeoutMs: 450)
    }

    /// Checks `(host, port)` pairs using batched non-blocking TCP sockets + `poll()`, returning
    /// only hosts with at least one open port along with their exact set of open ports.
    private static func probeOpenPorts(
        hosts: Set<String>,
        ports: [UInt16],
        timeoutMs: UInt64
    ) async -> [String: Set<UInt16>] {
        guard !hosts.isEmpty, !ports.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            var lim = rlimit()
            if getrlimit(RLIMIT_NOFILE, &lim) == 0 && lim.rlim_cur < 1024 {
                lim.rlim_cur = min(1024, lim.rlim_max)
                _ = setrlimit(RLIMIT_NOFILE, &lim)
            }
            let effectiveLimit = (getrlimit(RLIMIT_NOFILE, &lim) == 0) ? Int(lim.rlim_cur) : 256
            let batchSize = effectiveLimit >= 512 ? 254 : 96

            let sortedHosts = hosts.sorted()
            var targets: [(ip: String, port: UInt16)] = []
            targets.reserveCapacity(sortedHosts.count * ports.count)
            for port in ports {
                for ip in sortedHosts {
                    targets.append((ip, port))
                }
            }

            var openByHost: [String: Set<UInt16>] = [:]
            var idx = 0
            while idx < targets.count {
                let end = min(targets.count, idx + batchSize)
                let batch = targets[idx..<end]
                idx = end

                var pfds: [pollfd] = []
                var meta: [(ip: String, port: UInt16)] = []
                pfds.reserveCapacity(batch.count)
                meta.reserveCapacity(batch.count)

                for (ip, port) in batch {
                    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
                    guard fd >= 0 else { continue }
                    let flags = fcntl(fd, F_GETFL, 0)
                    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = port.bigEndian
                    inet_pton(AF_INET, ip, &addr.sin_addr)

                    let rc = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if rc == 0 {
                        openByHost[ip, default: []].insert(port)
                        close(fd)
                    } else if errno == EINPROGRESS {
                        pfds.append(pollfd(fd: fd, events: Int16(POLLOUT), revents: 0))
                        meta.append((ip, port))
                    } else {
                        close(fd)
                    }
                }

                if !pfds.isEmpty {
                    let deadlineMs = DispatchTime.now().uptimeNanoseconds / 1_000_000 + timeoutMs
                    var pending = pfds.count
                    while pending > 0 {
                        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
                        if nowMs >= deadlineMs { break }
                        let waitMs = Int32(min(100, deadlineMs - nowMs))
                        let ready = poll(&pfds, nfds_t(pfds.count), waitMs)
                        if ready <= 0 { break }
                        for i in 0..<pfds.count {
                            let rev = pfds[i].revents
                            if pfds[i].fd >= 0 && rev != 0 {
                                if (rev & Int16(POLLOUT)) != 0 {
                                    var sockErr: Int32 = 0
                                    var errLen = socklen_t(MemoryLayout<Int32>.size)
                                    if getsockopt(pfds[i].fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen) == 0 && sockErr == 0 {
                                        openByHost[meta[i].ip, default: []].insert(meta[i].port)
                                    }
                                }
                                close(pfds[i].fd)
                                pfds[i].fd = -1
                                pending -= 1
                            }
                        }
                    }
                    for i in 0..<pfds.count where pfds[i].fd >= 0 {
                        close(pfds[i].fd)
                    }
                }
            }
            return openByHost
        }.value
    }

    /// Returns unique `/24` IPv4 prefixes (e.g. `"192.168.1"`) for active private LAN interfaces on this Mac.
    private static func localPrivateSubnetPrefixes() -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(first) }

        var prefixes = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                if name.hasPrefix("en") {
                    var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buf)
                        let parts = ip.split(separator: ".")
                        if parts.count == 4, (ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.")) {
                            prefixes.insert("\(parts[0]).\(parts[1]).\(parts[2])")
                        }
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return Array(prefixes)
    }

    /// Reads private IPv4 neighbors from the local ARP cache on macOS so TVs on mDNS/SSDP-filtered routers are found automatically.
    private static func readARPNeighborIPs() async -> Set<String> {
        #if os(macOS)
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
        #else
        return Set<String>()
        #endif
    }

    /// Sends UDP SSDP M-SEARCH probes for Roku ECP, Samsung, LG webOS, and DIAL/SSDP devices.
    private static func browseSSDPHosts(timeoutSeconds: TimeInterval) async -> (hosts: Set<String>, locationsByHost: [String: Set<String>]) {
        await Task.detached(priority: .utility) {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return (Set<String>(), [:]) }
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
                "urn:lge-com:service:webos-second-screen:1",
                "urn:dial-multiscreen-org:service:dial:1",
                "ssdp:all",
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
            var locs: [String: Set<String>] = [:]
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
                            let text = String(decoding: buf[0..<received], as: UTF8.self)
                            for line in text.components(separatedBy: "\r\n") {
                                if line.lowercased().hasPrefix("location:") {
                                    let urlStr = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                                    let lower = urlStr.lowercased()
                                    if !urlStr.isEmpty && !lower.contains("wps_device.xml") && !lower.contains("rootdesc.xml") {
                                        locs[ip, default: []].insert(urlStr)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return (ips, locs)
        }.value
    }

    /// Uses NetServiceBrowser for Apple TV, Fire TV, Android/Google TV, and Vizio Bonjour services.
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
    private let androidTVBrowser = NetServiceBrowser()
    private let vizioBrowser = NetServiceBrowser()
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
            self.androidTVBrowser.delegate = self
            self.vizioBrowser.delegate = self
            self.airplayBrowser.searchForServices(ofType: "_airplay._tcp.", inDomain: "local.")
            self.companionBrowser.searchForServices(ofType: "_companion-link._tcp.", inDomain: "local.")
            self.fireTVBrowser.searchForServices(ofType: "_amzn-wplay._tcp.", inDomain: "local.")
            self.androidTVBrowser.searchForServices(ofType: "_androidtvremote2._tcp.", inDomain: "local.")
            self.vizioBrowser.searchForServices(ofType: "_viziocast._tcp.", inDomain: "local.")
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
        androidTVBrowser.stop()
        vizioBrowser.stop()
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
