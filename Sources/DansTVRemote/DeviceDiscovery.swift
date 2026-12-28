import Foundation
import Network
import Darwin
#if os(macOS)
import CoreWLAN
import SystemConfiguration
#endif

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

    struct ScanResult {
        let endpoints: [DiscoveredEndpoint]
        let localNetworkDenied: Bool
    }

    private static let sweepPorts: [UInt16] = [8001, 7000, 8060, 3001, 3000, 6466, 7345, 8080, 8009, 5555, 55000, 36669, 1926, 1925, 56789, 1400, 60128, 55001, 9741]
    private static let explicitExtraPorts: [UInt16] = [80, 9000, 60000, 8008, 10002, 23, 56001]

    static func scan(
        knownHosts: [String],
        explicitHosts: [String] = [],
        timeoutSeconds: TimeInterval = 2.5
    ) async -> [DiscoveredEndpoint] {
        await scanDetailed(knownHosts: knownHosts, explicitHosts: explicitHosts, timeoutSeconds: timeoutSeconds).endpoints
    }

    static func scanDetailed(
        knownHosts: [String],
        explicitHosts: [String] = [],
        timeoutSeconds: TimeInterval = 2.5
    ) async -> ScanResult {
        let isExplicit = !explicitHosts.isEmpty
        var openPortsByHost: [String: Set<UInt16>] = [:]
        var verifiedPortsByHost: [String: Set<UInt16>] = [:]
        var ssdpLocations: [String: Set<String>] = [:]
        var ssdpMacs: [String: String] = [:]
        var bonjourFireTVHosts = Set<String>()
        var localNetworkDenied = false

        if isExplicit {
            let ports = sweepPorts + explicitExtraPorts
            openPortsByHost = await probeOpenPorts(hosts: Set(explicitHosts), ports: ports, timeoutMs: 800)
            verifiedPortsByHost = openPortsByHost
            // Ensure explicitly entered hosts still get probed even if a slow Wi-Fi TV missed the port check
            for h in explicitHosts where openPortsByHost[h] == nil {
                openPortsByHost[h] = Set(ports)
            }
        } else {
            async let bonjourTask = browseBonjourHosts(timeoutSeconds: timeoutSeconds)
            async let ssdpTask = browseSSDPHosts(timeoutSeconds: min(2.0, timeoutSeconds))
            async let arpTask = readARPNeighborIPs()
            async let subnetTask = sweepLocalSubnetsForTVPorts()
            let (bonjourResult, ssdpResult, arpHosts, subnetOpenPorts) = await (bonjourTask, ssdpTask, arpTask, subnetTask)

            localNetworkDenied = bonjourResult.policyDenied
            bonjourFireTVHosts = bonjourResult.fireTVHosts
            openPortsByHost = subnetOpenPorts
            verifiedPortsByHost = subnetOpenPorts
            ssdpLocations = ssdpResult.locationsByHost
            ssdpMacs = ssdpResult.macByHost

            // Also run a fast targeted port check (including Sony :80, Vizio :9000, and Fire TV DIAL :60000) on known/Bonjour/SSDP/ARP hosts
            var priorityHosts = Set<String>(knownHosts)
            priorityHosts.formUnion(bonjourResult.hosts)
            priorityHosts.formUnion(ssdpResult.hosts)
            priorityHosts.formUnion(arpHosts)
            let priorityPorts = sweepPorts + [80, 9000, 60000, 10002, 23, 56001]
            let extraOpen = await probeOpenPorts(
                hosts: priorityHosts,
                ports: priorityPorts,
                timeoutMs: 650
            )
            for (ip, ports) in extraOpen {
                openPortsByHost[ip, default: []].formUnion(ports)
                verifiedPortsByHost[ip, default: []].formUnion(ports)
            }
            // Never drop Bonjour-discovered or previously known TV hosts if the fast raw TCP check missed them
            for ip in bonjourResult.hosts.union(knownHosts) where openPortsByHost[ip] == nil {
                openPortsByHost[ip] = Set(priorityPorts)
            }
            // Also keep any SSDP hosts that advertised a LOCATION URL
            for ip in ssdpResult.locationsByHost.keys where openPortsByHost[ip] == nil {
                openPortsByHost[ip] = []
            }

            AppLog.discovery.info("Discovery candidates with open TV ports: \(openPortsByHost.count) host(s) (bonjour=\(bonjourResult.hosts.count), sweep=\(subnetOpenPorts.count), priority=\(priorityHosts.count), denied=\(localNetworkDenied))")
        }

        var results: [DiscoveredEndpoint] = []
        var seenDeviceIds = Set<String>()
        await withTaskGroup(of: [DiscoveredEndpoint].self) { group in
            for (host, ports) in openPortsByHost {
                let locs = ssdpLocations[host] ?? []
                let verified = verifiedPortsByHost[host] ?? []
                let mac = ssdpMacs[host]
                let isFireBonjour = bonjourFireTVHosts.contains(host)
                group.addTask {
                    await probeHost(
                        host,
                        openPorts: ports,
                        verifiedOpenPorts: verified,
                        ssdpLocations: locs,
                        ssdpMac: mac,
                        isBonjourFireTV: isFireBonjour,
                        explicit: isExplicit
                    )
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
        let sorted = results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return ScanResult(endpoints: sorted, localNetworkDenied: localNetworkDenied && sorted.isEmpty)
    }

    /// Probes ONLY the protocols whose ports actually answered on `host`.
    private static func probeHost(
        _ host: String,
        openPorts: Set<UInt16>,
        verifiedOpenPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        ssdpMac: String?,
        isBonjourFireTV: Bool,
        explicit: Bool
    ) async -> [DiscoveredEndpoint] {
        let timeout: TimeInterval = explicit ? 2.5 : 1.8
        let checkApple = openPorts.contains(7000)
        let checkSamsung = openPorts.contains(8001) || verifiedOpenPorts.contains(55000)
        let checkRoku = openPorts.contains(8060)
        // Only check LG via webOS ports 3001/3000, NetCast plain HTTP :8080, or SSDP XML
        let checkLG = verifiedOpenPorts.contains(3001) || verifiedOpenPorts.contains(3000) || verifiedOpenPorts.contains(8080) || !ssdpLocations.isEmpty
        let checkVizio = openPorts.contains(7345) || openPorts.contains(9000)
        let checkSony = openPorts.contains(80)
        let checkAndroid = openPorts.contains(6466)
        let checkHisense = verifiedOpenPorts.contains(36669) || !ssdpLocations.isEmpty
        let checkPhilips = openPorts.contains(1926) || openPorts.contains(1925)
        let checkPanasonic = openPorts.contains(55000)
        let checkVestel = verifiedOpenPorts.contains(56789)
        let checkSharp = verifiedOpenPorts.contains(10002)
        // AV Receivers & Soundbars
        let checkDenon = verifiedOpenPorts.contains(23) || verifiedOpenPorts.contains(8080) || openPorts.contains(80) || !ssdpLocations.isEmpty
        let checkYamaha = openPorts.contains(80)
        let checkSonos = verifiedOpenPorts.contains(1400) || openPorts.contains(1400)
        let checkOnkyo = verifiedOpenPorts.contains(60128)
        let checkSamsungSB = verifiedOpenPorts.contains(55001) || verifiedOpenPorts.contains(56001)
        let checkLGSB = verifiedOpenPorts.contains(9741)

        async let appleTask: DiscoveredEndpoint? = checkApple ? probeAppleTV(host: host, timeoutSeconds: timeout) : nil
        async let samsungTask: DiscoveredEndpoint? = checkSamsung ? probeSamsung(host: host, verifiedOpenPorts: verifiedOpenPorts, ssdpLocations: ssdpLocations, timeoutSeconds: timeout) : nil
        async let rokuTask: DiscoveredEndpoint? = checkRoku ? probeRoku(host: host, timeoutSeconds: timeout) : nil
        async let lgTask: DiscoveredEndpoint? = checkLG ? probeLG(host: host, verifiedOpenPorts: verifiedOpenPorts, ssdpLocations: ssdpLocations, timeoutSeconds: timeout) : nil
        async let vizioTask: DiscoveredEndpoint? = checkVizio ? probeVizio(host: host, timeoutSeconds: timeout) : nil
        async let sonyTask: DiscoveredEndpoint? = checkSony ? probeSony(host: host, timeoutSeconds: timeout) : nil
        async let androidTask: DiscoveredEndpoint? = checkAndroid ? probeAndroidTV(host: host, timeoutSeconds: timeout) : nil
        async let hisenseTask: DiscoveredEndpoint? = checkHisense ? probeHisense(host: host, verifiedOpenPorts: verifiedOpenPorts, ssdpLocations: ssdpLocations, ssdpMac: ssdpMac, timeoutSeconds: timeout) : nil
        async let philipsTask: DiscoveredEndpoint? = checkPhilips ? probePhilips(host: host, ssdpMac: ssdpMac, timeoutSeconds: timeout) : nil
        async let panasonicTask: DiscoveredEndpoint? = checkPanasonic ? probePanasonic(host: host, ssdpMac: ssdpMac, timeoutSeconds: timeout) : nil
        async let vestelTask: DiscoveredEndpoint? = checkVestel ? probeVestel(host: host, ssdpLocations: ssdpLocations, ssdpMac: ssdpMac, timeoutSeconds: timeout) : nil
        async let sharpTask: DiscoveredEndpoint? = checkSharp ? probeSharp(host: host, timeoutSeconds: timeout) : nil
        async let denonTask: DiscoveredEndpoint? = checkDenon ? probeAudioReceiver(DenonMarantzClient.probeDeviceInfo(host: host, ssdpLocations: ssdpLocations, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil
        async let yamahaTask: DiscoveredEndpoint? = checkYamaha ? probeAudioReceiver(YamahaMusicCastClient.probeDeviceInfo(host: host, port: 80, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil
        async let sonosTask: DiscoveredEndpoint? = checkSonos ? probeAudioReceiver(SonosClient.probeDeviceInfo(host: host, port: 1400, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil
        async let onkyoTask: DiscoveredEndpoint? = checkOnkyo ? probeAudioReceiver(OnkyoPioneerClient.probeDeviceInfo(host: host, port: 60128, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil
        async let samsungSBTask: DiscoveredEndpoint? = checkSamsungSB ? probeAudioReceiver(SamsungSoundbarClient.probeDeviceInfo(host: host, port: verifiedOpenPorts.contains(56001) ? 56001 : 55001, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil
        async let lgSBTask: DiscoveredEndpoint? = checkLGSB ? probeAudioReceiver(LGSoundbarClient.probeDeviceInfo(host: host, port: 9741, timeoutSeconds: timeout), host: host, ssdpMac: ssdpMac) : nil

        let (apple, samsung, roku, lg, vizio, sony, android, hisense, philips, panasonic, vestel, sharp) = await (
            appleTask, samsungTask, rokuTask, lgTask, vizioTask, sonyTask, androidTask, hisenseTask, philipsTask, panasonicTask, vestelTask, sharpTask
        )
        let (denon, yamaha, sonos, onkyo, samsungSB, lgSB) = await (
            denonTask, yamahaTask, sonosTask, onkyoTask, samsungSBTask, lgSBTask
        )

        var found: [DiscoveredEndpoint] = []
        if let apple { found.append(apple) }
        if let panasonic { found.append(panasonic) }
        if let samsung, panasonic == nil { found.append(samsung) }
        if let roku { found.append(roku) }
        if let vizio { found.append(vizio) }
        if let philips {
            found.append(philips)
        } else if let sony {
            found.append(sony)
        } else if let android {
            found.append(android)
        }
        if let vestel, found.isEmpty { found.append(vestel) }
        if let hisense, found.isEmpty { found.append(hisense) }
        if let sharp, found.isEmpty { found.append(sharp) }
        // Audio receivers & soundbars (specific device fingerprints)
        if let sonos { found.append(sonos) }
        if let denon, found.isEmpty { found.append(denon) }
        if let yamaha, found.isEmpty { found.append(yamaha) }
        if let onkyo, found.isEmpty { found.append(onkyo) }
        if let samsungSB, found.isEmpty { found.append(samsungSB) }
        if let lgSB, found.isEmpty { found.append(lgSB) }
        // Only accept a generic port-only LG match if no other TV/audio brand already claimed this IP
        if let lg {
            if !lg.deviceId.hasPrefix("lg-") || found.isEmpty {
                found.append(lg)
            }
        }

        // Only probe Fire TV if this IP wasn't already identified as another TV brand AND a Fire TV port/signal is present
        let checkFire = openPorts.contains(8080)
            || openPorts.contains(8009)
            || openPorts.contains(5555)
            || openPorts.contains(60000)
            || isBonjourFireTV
        if found.isEmpty && checkFire {
            if let fire = await probeFireTV(
                host: host,
                ssdpLocations: ssdpLocations,
                ssdpMac: ssdpMac,
                timeoutSeconds: timeout
            ) {
                found.append(fire)
            }
        }
        return found
    }

    /// Rejects non-Apple-TV Apple devices (Macs, iPhones, iPads, HomePods) that advertise
    /// AirPlay Receiver (:7000) and Companion Link (:49153).
    static func isExcludedNonAppleTVModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.hasPrefix("appletv") { return false }
        let excludedPrefixes = ["mac", "imac", "iphone", "ipad", "ipod", "audioaccessory", "watch", "realitydevice"]
        return excludedPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func probeAppleTV(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await AirPlayMRPClient.probeDeviceInfo(host: host, port: 7000, timeoutSeconds: timeoutSeconds) else {
            return nil
        }
        if isExcludedNonAppleTVModel(info.model) {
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

    private static func probeSamsung(
        host: String,
        verifiedOpenPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        if let info = await SamsungTVClient.probeDeviceInfo(host: host, port: 8001, timeoutSeconds: timeoutSeconds) {
            return DiscoveredEndpoint(
                name: info.name,
                host: host,
                platform: .samsung,
                model: info.modelName,
                os: info.os,
                deviceId: info.id,
                companionPort: 0,
                airplayPort: 0,
                servicePort: info.isLegacyEncrypted ? 8000 : (info.tokenAuthSupport ? 8002 : 8001),
                macAddress: info.wifiMac,
                adbAvailable: false
            )
        }
        // Fallback: 2011–2013 legacy Samsung D/E/F-series (TCP :55000 + Samsung SSDP XML)
        if verifiedOpenPorts.contains(55000) {
            for loc in ssdpLocations {
                guard let url = URL(string: loc) else { continue }
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = timeoutSeconds
                let sess = URLSession(configuration: config)
                defer { sess.invalidateAndCancel() }
                if let (data, resp) = try? await sess.data(from: url),
                   let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    let text = String(decoding: data, as: UTF8.self)
                    if let info = SamsungLegacyClient.parseLegacySSDPXML(text, host: host) {
                        return DiscoveredEndpoint(
                            name: info.name,
                            host: host,
                            platform: .samsung,
                            model: info.modelName,
                            os: info.os,
                            deviceId: info.id,
                            companionPort: 0,
                            airplayPort: 0,
                            servicePort: 55000,
                            macAddress: info.wifiMac,
                            adbAvailable: false
                        )
                    }
                }
            }
        }
        return nil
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
        verifiedOpenPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        // Check SSDP description XML for both LG webOS and legacy LG NetCast (2012–2014, HTTP :8080)
        var netCastSSDPInfo: LGDeviceInfo?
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
                    if verifiedOpenPorts.contains(3001) || verifiedOpenPorts.contains(3000) || text.localizedCaseInsensitiveContains("webOS") {
                        return DiscoveredEndpoint(
                            name: info.name,
                            host: host,
                            platform: .lg,
                            model: info.modelName,
                            os: info.os,
                            deviceId: info.id,
                            companionPort: 0,
                            airplayPort: 0,
                            servicePort: verifiedOpenPorts.contains(3001) ? 3001 : (verifiedOpenPorts.contains(3000) ? 3000 : info.port),
                            macAddress: info.macAddress,
                            adbAvailable: false
                        )
                    }
                }
                if netCastSSDPInfo == nil, let nc = LGNetCastClient.parseSSDPDescriptionXML(text, host: host) {
                    netCastSSDPInfo = nc
                }
            }
        }
        // Only classify webOS by port if 3001 or 3000 was genuinely open AND completes an actual WebSocket handshake
        let candidatePorts: [UInt16] = [3001, 3000].filter { verifiedOpenPorts.contains($0) }
        for port in candidatePorts {
            if await LGTVClient.probeWebOSHandshake(host: host, port: port, timeoutSeconds: min(1.0, timeoutSeconds)) {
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
        }
        // Legacy LG NetCast (2012–2014): plain HTTP :8080 ROAP/UDAP
        if verifiedOpenPorts.contains(8080),
           let ncHTTP = await LGNetCastClient.probeHTTP(host: host, port: 8080, timeoutSeconds: min(1.0, timeoutSeconds)) {
            let best = netCastSSDPInfo ?? ncHTTP
            return DiscoveredEndpoint(
                name: best.name,
                host: host,
                platform: .lg,
                model: best.modelName,
                os: "NetCast",
                deviceId: best.id,
                companionPort: 0,
                airplayPort: 0,
                servicePort: 8080,
                macAddress: best.macAddress,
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

    private static func probeVestel(
        host: String,
        ssdpLocations: Set<String>,
        ssdpMac: String?,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        guard let info = await VestelTVClient.probeDeviceInfo(
            host: host,
            port: 56789,
            ssdpLocations: ssdpLocations,
            timeoutSeconds: min(1.4, timeoutSeconds)
        ) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .vestel,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: ssdpMac ?? info.macAddress,
            adbAvailable: false
        )
    }

    private static func probeSharp(host: String, timeoutSeconds: TimeInterval) async -> DiscoveredEndpoint? {
        guard let info = await SharpAquosClient.probeDeviceInfo(host: host, port: 10002, timeoutSeconds: min(1.3, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .sharp,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: nil,
            adbAvailable: false
        )
    }

    private static func probePanasonic(
        host: String,
        ssdpMac: String?,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        guard let info = await PanasonicVieraClient.probeDeviceInfo(host: host, port: 55000, timeoutSeconds: min(1.5, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .panasonic,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: ssdpMac ?? info.macAddress,
            adbAvailable: false
        )
    }

    private static func probePhilips(
        host: String,
        ssdpMac: String?,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        guard let info = await PhilipsTVClient.probeDeviceInfo(host: host, timeoutSeconds: min(1.6, timeoutSeconds)) else {
            return nil
        }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: .philips,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: ssdpMac ?? info.macAddress,
            adbAvailable: false
        )
    }

    private static func probeHisense(
        host: String,
        verifiedOpenPorts: Set<UInt16>,
        ssdpLocations: Set<String>,
        ssdpMac: String?,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        var ssdpInfo: HisenseVIDAADeviceInfo?
        for loc in ssdpLocations {
            guard let url = URL(string: loc) else { continue }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeoutSeconds
            let sess = URLSession(configuration: config)
            defer { sess.invalidateAndCancel() }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if let info = HisenseVIDAAClient.parseSSDPDescriptionXML(text, host: host) {
                    ssdpInfo = info
                    break
                }
            }
        }
        if verifiedOpenPorts.contains(36669),
           let mqttInfo = await HisenseVIDAAClient.probeMQTT(host: host, port: 36669, timeoutSeconds: min(1.5, timeoutSeconds)) {
            let best = ssdpInfo ?? mqttInfo
            return DiscoveredEndpoint(
                name: best.name,
                host: host,
                platform: .hisense,
                model: best.model,
                os: best.os,
                deviceId: best.id,
                companionPort: 0,
                airplayPort: 0,
                servicePort: 36669,
                macAddress: ssdpMac ?? best.macAddress,
                adbAvailable: false
            )
        }
        return nil
    }

    private static func probeAudioReceiver(
        _ infoTask: @autoclosure () async -> AudioReceiverDeviceInfo?,
        host: String,
        ssdpMac: String?
    ) async -> DiscoveredEndpoint? {
        guard let info = await infoTask() else { return nil }
        return DiscoveredEndpoint(
            name: info.name,
            host: host,
            platform: info.platform,
            model: info.model,
            os: info.os,
            deviceId: info.id,
            companionPort: 0,
            airplayPort: 0,
            servicePort: info.port,
            macAddress: ssdpMac ?? info.macAddress,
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
        ssdpMac: String?,
        timeoutSeconds: TimeInterval
    ) async -> DiscoveredEndpoint? {
        if let info = await FireTVClient.probeDeviceInfo(
            host: host,
            ssdpLocations: ssdpLocations,
            timeoutSeconds: timeoutSeconds
        ) {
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
                macAddress: ssdpMac ?? info.macAddress,
                adbAvailable: info.adbAvailable
            )
        }
        return nil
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
        let localIPs = localPrivateIPs()
        let prefixes = localPrivateSubnetPrefixes()
        guard !prefixes.isEmpty else { return [:] }
        var hosts = Set<String>()
        hosts.reserveCapacity(prefixes.count * 254)
        for prefix in prefixes {
            for hostNum in 1...254 {
                let candidate = "\(prefix).\(hostNum)"
                if !isExcludedAutoScanHost(candidate, localIPs: localIPs) {
                    hosts.insert(candidate)
                }
            }
        }
        let allHosts = hosts
        #if os(iOS)
        // Split across 2 gentle workers on iOS Wi-Fi so the full /24 sweep completes quickly without TX queue drops
        let mid = sweepPorts.count / 2
        let firstHalf = Array(sweepPorts[..<mid])
        let secondHalf = Array(sweepPorts[mid...])
        async let part1 = probeOpenPorts(hosts: allHosts, ports: firstHalf, timeoutMs: 550)
        async let part2 = probeOpenPorts(hosts: allHosts, ports: secondHalf, timeoutMs: 550)
        var merged = await part1
        for (ip, ports) in await part2 {
            merged[ip, default: []].formUnion(ports)
        }
        return merged
        #else
        return await probeOpenPorts(hosts: allHosts, ports: sweepPorts, timeoutMs: 450)
        #endif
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
            #if os(iOS)
            let batchSize = min(128, max(32, effectiveLimit / 4))
            #else
            let batchSize = effectiveLimit >= 512 ? 254 : 96
            #endif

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

                var launchedInBatch = 0
                for (ip, port) in batch {
                    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
                    guard fd >= 0 else { continue }
                    var noSigPipe: Int32 = 1
                    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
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

                    #if os(iOS)
                    launchedInBatch += 1
                    if launchedInBatch % 32 == 0 {
                        usleep(1500)
                    }
                    #endif
                }

                if !pfds.isEmpty {
                    let deadlineMs = DispatchTime.now().uptimeNanoseconds / 1_000_000 + timeoutMs
                    var pending = pfds.count
                    while pending > 0 {
                        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
                        if nowMs >= deadlineMs { break }
                        let waitMs = Int32(min(100, deadlineMs - nowMs))
                        let ready = poll(&pfds, nfds_t(pfds.count), waitMs)
                        if ready < 0 {
                            if errno == EINTR { continue }
                            break
                        }
                        if ready == 0 {
                            // Wait slice elapsed without events; keep polling until overall deadlineMs
                            continue
                        }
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

    /// Returns active private IPv4 addresses assigned to this device's LAN interfaces.
    static func localPrivateIPs() -> Set<String> {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(first) }

        var ips = Set<String>()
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
                            ips.insert(ip)
                        }
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return ips
    }

    static func isExcludedAutoScanHost(_ host: String, localIPs: Set<String> = []) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if localIPs.contains(trimmed) { return true }
        if trimmed.hasPrefix("127.") || trimmed.hasPrefix("0.") || trimmed == "localhost" { return true }
        return false
    }

    /// Returns unique `/24` IPv4 prefixes (e.g. `"192.168.1"`) for active private LAN interfaces on this device.
    static func localPrivateSubnetPrefixes() -> [String] {
        var prefixes = Set<String>()
        for ip in localPrivateIPs() {
            let parts = ip.split(separator: ".")
            if parts.count == 4 {
                prefixes.insert("\(parts[0]).\(parts[1]).\(parts[2])")
            }
        }
        return Array(prefixes)
    }

    /// Best-effort, zero-permission display name for the current local network (Wi-Fi SSID when
    /// available without redaction, or a descriptive local DNS domain name). Returns `nil` when
    /// the OS redacts the SSID and no descriptive local domain is advertised.
    static func currentNetworkDisplayName() -> String? {
        #if os(macOS)
        if let ssid = sanitizeNetworkNameCandidate(CWWiFiClient.shared().interface()?.ssid()) {
            return ssid
        }
        if let store = SCDynamicStoreCreate(nil, "DansTVRemote" as CFString, nil, nil),
           let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] {
            if let domain = sanitizeDNSDomainCandidate(dns["DomainName"] as? String) {
                return domain
            }
            if let searchDomains = dns["SearchDomains"] as? [String] {
                for domain in searchDomains {
                    if let candidate = sanitizeDNSDomainCandidate(domain) {
                        return candidate
                    }
                }
            }
        }
        #endif
        return nil
    }

    static func sanitizeNetworkNameCandidate(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "<redacted>" || lower == "redacted" || lower == "unknown" {
            return nil
        }
        return trimmed
    }

    static func sanitizeDNSDomainCandidate(_ raw: String?) -> String? {
        guard let cleaned = raw?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))),
              !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        let genericExact: Set<String> = [
            "local", "localdomain", "lan", "home", "home.arpa", "arpa",
            "dhcp", "internal", "intranet", "corp", "router", "invalid", "example"
        ]
        if genericExact.contains(lower) { return nil }
        let genericSuffixes = [
            "attlocal.net", "comcast.net", "xfinity.com", "spectrum.com",
            "charter.com", "verizon.net", "cox.net", "frontiernet.net",
            "centurylink.net", "optimum.net", "suddenlink.net", "mediacombb.net",
            "in-addr.arpa"
        ]
        if genericSuffixes.contains(where: { lower == $0 || lower.hasSuffix(".\($0)") }) {
            return nil
        }
        // Strip trailing generic local suffixes like ".lan" or ".local" for a cleaner label
        for suffix in [".local", ".lan", ".localdomain", ".home.arpa", ".internal"] {
            if lower.hasSuffix(suffix) {
                let stem = String(cleaned.dropLast(suffix.count))
                if !stem.isEmpty && !genericExact.contains(stem.lowercased()) {
                    return stem
                }
                return nil
            }
        }
        return cleaned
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
    private static func browseSSDPHosts(timeoutSeconds: TimeInterval) async -> (hosts: Set<String>, locationsByHost: [String: Set<String>], macByHost: [String: String]) {
        await Task.detached(priority: .utility) {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return (Set<String>(), [:], [:]) }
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
                "urn:schemas-upnp-org:device:ZonePlayer:1",
                "urn:schemas-upnp-org:device:MediaRenderer:1",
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
            var macs: [String: String] = [:]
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
                            if macs[ip] == nil, let mac = FireTVClient.parseSSDPWakeupMAC(from: text) {
                                macs[ip] = mac
                            }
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
            return (ips, locs, macs)
        }.value
    }

    /// Uses Network.framework's `NWBrowser` + IPv4 endpoint resolution for Apple TV, Samsung,
    /// Fire TV, Android/Google TV, and Vizio Bonjour services, and detects iOS Local Network denials.
    private static func browseBonjourHosts(timeoutSeconds: TimeInterval) async -> (hosts: Set<String>, fireTVHosts: Set<String>, policyDenied: Bool) {
        await withCheckedContinuation { cont in
            let resolver = NWBonjourResolver(timeout: timeoutSeconds) { hosts, fireTVHosts, denied in
                cont.resume(returning: (hosts, fireTVHosts, denied))
            }
            resolver.start()
        }
    }
}

private final class NWBonjourResolver {
    private static let serviceTypes: [String] = [
        "_airplay._tcp",
        "_companion-link._tcp",
        "_raop._tcp",
        "_amzn-wplay._tcp",
        "_androidtvremote2._tcp",
        "_googlecast._tcp",
        "_viziocast._tcp",
        "_samsungmsf._tcp",
        "_hisense._tcp",
    ]

    private let queue = DispatchQueue(label: "com.americandigitalservices.danstvremote.bonjour")
    private var browsers: [NWBrowser] = []
    private var resolvers: [NWConnection] = []
    private var seenEndpoints = Set<NWEndpoint>()
    private var resolvedHosts = Set<String>()
    private var fireTVHosts = Set<String>()
    private var policyDenied = false
    private let timeout: TimeInterval
    private let completion: (Set<String>, Set<String>, Bool) -> Void
    private var finished = false

    init(timeout: TimeInterval, completion: @escaping (Set<String>, Set<String>, Bool) -> Void) {
        self.timeout = timeout
        self.completion = completion
    }

    func start() {
        queue.async {
            self.startOnQueue()
        }
    }

    private func startOnQueue() {
        for type in Self.serviceTypes {
            let params = NWParameters()
            params.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: params)
            browser.stateUpdateHandler = { [weak self] state in
                guard let self, !self.finished else { return }
                if case .waiting(let err) = state {
                    if case .dns(let dnsErr) = err, dnsErr == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        self.policyDenied = true
                    }
                } else if case .failed(let err) = state {
                    if case .dns(let dnsErr) = err, dnsErr == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        self.policyDenied = true
                    }
                }
            }
            let isFireTVService = (type == "_amzn-wplay._tcp")
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self, !self.finished else { return }
                for result in results {
                    if !self.seenEndpoints.contains(result.endpoint) {
                        self.seenEndpoints.insert(result.endpoint)
                        self.resolveEndpoint(result.endpoint, isFireTVService: isFireTVService)
                    }
                }
            }
            browsers.append(browser)
            browser.start(queue: queue)
        }

        queue.asyncAfter(deadline: .now() + timeout) {
            self.finish()
        }
    }

    private func resolveEndpoint(_ endpoint: NWEndpoint, isFireTVService: Bool) {
        let params = NWParameters.udp
        if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }
        let conn = NWConnection(to: endpoint, using: params)
        resolvers.append(conn)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, !self.finished else {
                conn?.cancel()
                return
            }
            switch state {
            case .ready:
                if let remote = conn?.currentPath?.remoteEndpoint,
                   case .hostPort(let host, _) = remote,
                   case .ipv4(let ipv4) = host {
                    let raw = ipv4.rawValue
                    if raw.count == 4 {
                        var inAddr = in_addr()
                        _ = withUnsafeMutableBytes(of: &inAddr) { dst in
                            raw.copyBytes(to: dst)
                        }
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if inet_ntop(AF_INET, &inAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                            let ip = String(cString: buf)
                            if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                                self.resolvedHosts.insert(ip)
                                if isFireTVService {
                                    self.fireTVHosts.insert(ip)
                                }
                            }
                        }
                    }
                }
                conn?.cancel()
            case .waiting(let err):
                if case .dns(let dnsErr) = err, dnsErr == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                    self.policyDenied = true
                }
            case .failed:
                conn?.cancel()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        for b in browsers { b.cancel() }
        for c in resolvers { c.cancel() }
        browsers.removeAll()
        resolvers.removeAll()
        completion(resolvedHosts, fireTVHosts, policyDenied)
    }
}
