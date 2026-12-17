import Foundation

// MARK: - Fire TV Errors & Info

enum FireTVError: LocalizedError {
    case invalidURL
    case pairingFailed(String)
    case notPaired
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Fire TV address"
        case .pairingFailed(let msg): return "Fire TV pairing failed: \(msg)"
        case .notPaired: return "Fire TV is not paired"
        case .requestFailed(let msg): return "Fire TV error: \(msg)"
        }
    }
}

struct FireTVDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let nativePort: UInt16
    let dialPort: UInt16
    let macAddress: String?
    let adbAvailable: Bool

    init(
        id: String,
        name: String,
        model: String,
        os: String,
        nativePort: UInt16,
        dialPort: UInt16 = 8009,
        macAddress: String? = nil,
        adbAvailable: Bool
    ) {
        self.id = id
        self.name = name
        self.model = model
        self.os = os
        self.nativePort = nativePort
        self.dialPort = dialPort
        self.macAddress = macAddress
        self.adbAvailable = adbAvailable
    }
}

struct FireTVNativeRoute: Equatable {
    let path: String
    let action: String
    let fallbackPath: String?
}

// MARK: - Unified Amazon Fire TV Client (Native PIN HTTPS + DIAL Wake + Optional Pure-Swift ADB)

actor FireTVClient {
    let host: String
    let nativePort: UInt16
    let dialPort: UInt16
    let adbPort: UInt16

    private static let fireTVApiKey = "0987654321"
    private static let fireTVUserAgent = "okhttp/4.10.0"

    private let session: URLSession
    private let trustDelegate: LocalLANTrustDelegate
    private var clientToken: String?
    private var adbClient: ADBClient?
    private(set) var useADB: Bool = false

    init(host: String, nativePort: UInt16 = 8080, dialPort: UInt16 = 8009, adbPort: UInt16 = 5555) {
        self.host = host
        self.nativePort = nativePort
        self.dialPort = dialPort
        self.adbPort = adbPort
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        self.trustDelegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Discovery Probe & DIAL Wake

    static func probeDeviceInfo(
        host: String,
        ssdpLocations: Set<String> = [],
        timeoutSeconds: TimeInterval = 1.5
    ) async -> FireTVDeviceInfo? {
        // Check Fire TV HTTPS remote endpoint (:8080), DIAL description + FireTVRemote app (:60000/:8009),
        // and optional ADB (:5555) in parallel.
        async let nativeCheck = probeNativeEndpoint(host: host, port: 8080, timeoutSeconds: timeoutSeconds)
        async let dialCheck = probeDIALEndpoint(host: host, ssdpLocations: ssdpLocations, timeoutSeconds: timeoutSeconds)
        async let adbCheck = ADBClient.probePort(host: host, port: 5555, timeoutSeconds: min(0.8, timeoutSeconds))

        let (nativeInfo, dialInfo, adbOpen) = await (nativeCheck, dialCheck, adbCheck)

        if let info = nativeInfo {
            // Unauthenticated /v1/FireTV commonly returns HTTP 403 without device metadata, so prefer
            // richer DIAL dd.xml name/model/UDN whenever native metadata fell back to generic values.
            let name = (!info.hasRealName ? dialInfo?.name : nil) ?? info.name
            let id = (!info.hasRealId ? dialInfo?.id : nil) ?? info.id
            let model = (!info.hasRealModel ? dialInfo?.model : nil) ?? info.model
            return FireTVDeviceInfo(
                id: id,
                name: name,
                model: model,
                os: "Fire OS",
                nativePort: 8080,
                dialPort: dialInfo?.dialPort ?? 8009,
                macAddress: nil,
                adbAvailable: adbOpen
            )
        }
        if let dial = dialInfo, dial.isFireTV {
            return FireTVDeviceInfo(
                id: dial.id,
                name: dial.name,
                model: dial.model,
                os: "Fire OS",
                nativePort: 8080,
                dialPort: dial.dialPort,
                macAddress: nil,
                adbAvailable: adbOpen
            )
        }
        if adbOpen {
            return FireTVDeviceInfo(
                id: "firetv-adb-\(host)",
                name: "Fire TV (\(host))",
                model: "Fire TV (ADB)",
                os: "Fire OS",
                nativePort: 8080,
                dialPort: 8009,
                macAddress: nil,
                adbAvailable: true
            )
        }
        return nil
    }

    /// Wakes the dormant Fire TV Lightning HTTPS remote service (:8080) via DIAL launch.
    /// On Fire OS 7+ and Fire TV Edition TVs (Insignia, Toshiba, Omni, etc.), port 8080 stays
    /// closed until `POST http://<host>:8009/apps/FireTVRemote` is called.
    @discardableResult
    static func wakeNativeRemoteService(
        host: String,
        dialPort: UInt16 = 8009,
        timeoutSeconds: TimeInterval = 2.0
    ) async -> Bool {
        guard let url = URL(string: "http://\(host):\(dialPort)/apps/FireTVRemote") else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let wakeSession = URLSession(configuration: config)
        defer { wakeSession.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data()
        do {
            let (_, resp) = try await wakeSession.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                AppLog.firetv.debug("Fire TV DIAL wake succeeded for \(host):\(dialPort) (HTTP \(http.statusCode))")
                return true
            }
        } catch {
            AppLog.firetv.debug("Fire TV DIAL wake failed for \(host):\(dialPort): \(error.localizedDescription)")
        }
        return false
    }

    private struct NativeProbeResult {
        let id: String
        let name: String
        let model: String
        let hasRealId: Bool
        let hasRealName: Bool
        let hasRealModel: Bool
    }

    private static func probeNativeEndpoint(host: String, port: UInt16, timeoutSeconds: TimeInterval) async -> NativeProbeResult? {
        guard let url = URL(string: "https://\(host):\(port)/v1/FireTV") else { return nil }
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { probeSession.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(fireTVUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await probeSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            // Fire TV Lightning HTTPS responds 200, 401, or 403 on /v1/FireTV
            guard http.statusCode == 200 || http.statusCode == 401 || http.statusCode == 403 else {
                return nil
            }
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let rawName = (dict["friendlyName"] as? String) ?? (dict["name"] as? String)
                let rawId = (dict["deviceId"] as? String) ?? (dict["dsn"] as? String)
                let rawModel = dict["model"] as? String
                return NativeProbeResult(
                    id: rawId ?? "firetv-\(host)",
                    name: rawName ?? "Fire TV (\(host))",
                    model: rawModel ?? "Amazon Fire TV",
                    hasRealId: rawId != nil,
                    hasRealName: rawName != nil,
                    hasRealModel: rawModel != nil
                )
            }
            return NativeProbeResult(
                id: "firetv-\(host)",
                name: "Fire TV (\(host))",
                model: "Amazon Fire TV",
                hasRealId: false,
                hasRealName: false,
                hasRealModel: false
            )
        } catch {
            return nil
        }
    }

    private struct DIALProbeResult {
        let id: String
        let name: String
        let model: String
        let dialPort: UInt16
        let isFireTV: Bool
    }

    private static func probeDIALEndpoint(
        host: String,
        ssdpLocations: Set<String>,
        timeoutSeconds: TimeInterval
    ) async -> DIALProbeResult? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        // Gather candidate DIAL description URLs: SSDP LOCATIONs first, then standard Fire TV ports/paths
        var descURLs: [URL] = []
        var seen = Set<String>()
        for loc in ssdpLocations {
            let lower = loc.lowercased()
            if (lower.contains(".xml") || lower.contains(":60000") || lower.contains(":8008")),
               let u = URL(string: loc), seen.insert(u.absoluteString).inserted {
                descURLs.append(u)
            }
        }
        for candidate in [
            "http://\(host):60000/dd.xml",
            "http://\(host):60000/upnp/dev/desc.xml",
            "http://\(host):8008/upnp/dev/desc.xml",
            "http://\(host):8008/ssdp/device-desc.xml",
        ] {
            if let u = URL(string: candidate), seen.insert(u.absoluteString).inserted {
                descURLs.append(u)
            }
        }

        var parsedDesc: (id: String, name: String, model: String, isExplicitAmazon: Bool)?
        var discoveredAppBaseURL: URL?

        for url in descURLs {
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if let appURLHeader = http.value(forHTTPHeaderField: "Application-URL"),
                   let base = URL(string: appURLHeader.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    discoveredAppBaseURL = base
                }
                if let parsed = parseDIALDescriptionXML(text, host: host) {
                    parsedDesc = parsed
                    break
                }
            }
        }

        // Check DIAL `FireTVRemote` app endpoint (definitive fingerprint for ALL Fire TV & Fire TV Edition models,
        // including Insignia, Toshiba, Omni, Pioneer, and Fire OS 7+ TVs whose dd.xml lists the OEM manufacturer).
        var remoteAppURLs: [URL] = []
        if let base = discoveredAppBaseURL {
            let trimmed = base.absoluteString.hasSuffix("/") ? base.absoluteString : base.absoluteString + "/"
            if let u = URL(string: "\(trimmed)FireTVRemote") {
                remoteAppURLs.append(u)
            }
        }
        if let defaultURL = URL(string: "http://\(host):8009/apps/FireTVRemote"),
           !remoteAppURLs.contains(defaultURL) {
            remoteAppURLs.append(defaultURL)
        }

        var confirmedFireTVRemote = false
        var confirmedDialPort: UInt16 = UInt16(discoveredAppBaseURL?.port ?? 8009)
        for url in remoteAppURLs {
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if isFireTVRemoteDIALResponse(text) {
                    confirmedFireTVRemote = true
                    if let p = url.port { confirmedDialPort = UInt16(p) }
                    break
                }
            }
        }

        let isFireTV = confirmedFireTVRemote || (parsedDesc?.isExplicitAmazon == true)
        if let parsed = parsedDesc {
            return DIALProbeResult(
                id: parsed.id,
                name: parsed.name,
                model: parsed.model,
                dialPort: confirmedDialPort,
                isFireTV: isFireTV
            )
        }
        if confirmedFireTVRemote {
            return DIALProbeResult(
                id: "firetv-\(host)",
                name: "Fire TV (\(host))",
                model: "Amazon Fire TV",
                dialPort: confirmedDialPort,
                isFireTV: true
            )
        }
        return nil
    }

    static func parseDIALDescriptionXML(
        _ xml: String,
        host: String
    ) -> (id: String, name: String, model: String, isExplicitAmazon: Bool)? {
        guard xml.localizedCaseInsensitiveContains("<device") else { return nil }
        let name = extractXMLTag("friendlyName", from: xml)
        let manufacturer = extractXMLTag("manufacturer", from: xml)
        let modelName = extractXMLTag("modelName", from: xml)
        let udn = extractXMLTag("UDN", from: xml)
        guard name != nil || modelName != nil || udn != nil else { return nil }

        let combinedModel: String
        if let mfg = manufacturer, let mod = modelName {
            if mod.localizedCaseInsensitiveContains(mfg) {
                combinedModel = mod
            } else {
                combinedModel = "\(mfg) \(mod)"
            }
        } else {
            combinedModel = modelName ?? manufacturer ?? "Amazon Fire TV"
        }

        let isExplicitAmazon = xml.localizedCaseInsensitiveContains("Amazon")
            || xml.localizedCaseInsensitiveContains("Fire TV")
            || xml.localizedCaseInsensitiveContains("FireTV")
            || xml.localizedCaseInsensitiveContains("AFT")

        return (
            id: udn ?? "firetv-\(host)",
            name: name ?? "Fire TV",
            model: combinedModel,
            isExplicitAmazon: isExplicitAmazon
        )
    }

    static func isFireTVRemoteDIALResponse(_ xml: String) -> Bool {
        guard let appName = extractXMLTag("name", from: xml) else { return false }
        return appName.caseInsensitiveCompare("FireTVRemote") == .orderedSame
    }

    /// Parses `WAKEUP: MAC=aa:bb:cc:dd:ee:ff;Timeout=20` from SSDP responses.
    static func parseSSDPWakeupMAC(from ssdpResponse: String) -> String? {
        for line in ssdpResponse.components(separatedBy: CharacterSet.newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("wakeup:") else { continue }
            let body = trimmed.dropFirst("wakeup:".count)
            for part in body.split(separator: ";") {
                let kv = part.trimmingCharacters(in: .whitespaces)
                if kv.lowercased().hasPrefix("mac=") {
                    let mac = String(kv.dropFirst("mac=".count)).trimmingCharacters(in: .whitespaces).lowercased()
                    let hexGroups = mac.split(separator: ":")
                    if hexGroups.count == 6,
                       hexGroups.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }),
                       mac != "00:00:00:00:00:00" && mac != "ff:ff:ff:ff:ff:ff" {
                        return mac
                    }
                }
            }
        }
        return nil
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>", options: .caseInsensitive),
              let endRange = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    // MARK: - Connection & Native PIN Pairing

    func connectNative(clientToken: String) {
        self.clientToken = clientToken
        self.useADB = false
    }

    func connectADB() async throws {
        let adb = ADBClient(host: host, port: adbPort)
        try await adb.connect()
        self.adbClient = adb
        self.useADB = true
    }

    func disconnect() async {
        await adbClient?.disconnect()
        adbClient = nil
    }

    private func isConnectionRetryableError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain else { return false }
        return nsErr.code == NSURLErrorCannotConnectToHost
            || nsErr.code == NSURLErrorNetworkConnectionLost
            || nsErr.code == NSURLErrorTimedOut
            || nsErr.code == NSURLErrorCannotFindHost
    }

    private func performNativeRequestWithWakeRetry(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: req)
        } catch {
            guard isConnectionRetryableError(error) else { throw error }
            // On Fire OS 7+ / Fire TV Edition, :8080 sleeps when idle until woken via DIAL POST
            let woke = await Self.wakeNativeRemoteService(host: host, dialPort: dialPort, timeoutSeconds: 2.0)
            guard woke else { throw error }
            // Give the FireTVRemote HTTPS listener a brief moment to bind port 8080
            var lastError: Error = error
            for delayNs: UInt64 in [500_000_000, 900_000_000] {
                try? await Task.sleep(nanoseconds: delayNs)
                do {
                    return try await session.data(for: req)
                } catch {
                    lastError = error
                    if !isConnectionRetryableError(error) { throw error }
                }
            }
            throw lastError
        }
    }

    /// Displays the 4-digit pairing PIN on the Fire TV screen (no Developer Options required).
    func startNativePairing() async throws {
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV/pin/display") else {
            throw FireTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["friendlyName": "Dan's TV Remote"]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await performNativeRequestWithWakeRetry(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let text = String(decoding: data, as: UTF8.self)
            throw FireTVError.pairingFailed("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0) \(text)")
        }
    }

    /// Verifies the 4-digit PIN displayed on the Fire TV and returns the persisted client token.
    func finishNativePairing(pin: String) async throws -> String {
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV/pin/verify") else {
            throw FireTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["pin": pin]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await performNativeRequestWithWakeRetry(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let text = String(decoding: data, as: UTF8.self)
            throw FireTVError.pairingFailed("PIN rejected (\(text))")
        }

        var token: String?
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            token = (dict["description"] as? String)
                ?? (dict["clientToken"] as? String)
                ?? (dict["token"] as? String)
        }
        if token == nil {
            token = http.value(forHTTPHeaderField: "X-Client-Token")
        }
        guard let finalToken = token, !finalToken.isEmpty else {
            throw FireTVError.pairingFailed("Fire TV did not return a client token")
        }
        self.clientToken = finalToken
        self.useADB = false
        return finalToken
    }

    // MARK: - Command Dispatch (Native HTTPS or ADB)

    static func mapCommandToNativeAction(_ command: String) -> String? {
        nativeCommandRoute(for: command)?.action
    }

    static func nativeCommandRoute(for command: String) -> FireTVNativeRoute? {
        switch command {
        case "up": return FireTVNativeRoute(path: "/v1/FireTV", action: "dpad_up", fallbackPath: nil)
        case "down": return FireTVNativeRoute(path: "/v1/FireTV", action: "dpad_down", fallbackPath: nil)
        case "left": return FireTVNativeRoute(path: "/v1/FireTV", action: "dpad_left", fallbackPath: nil)
        case "right": return FireTVNativeRoute(path: "/v1/FireTV", action: "dpad_right", fallbackPath: nil)
        case "select": return FireTVNativeRoute(path: "/v1/FireTV", action: "select", fallbackPath: nil)
        case "menu": return FireTVNativeRoute(path: "/v1/FireTV", action: "back", fallbackPath: nil)
        case "home": return FireTVNativeRoute(path: "/v1/FireTV", action: "home", fallbackPath: nil)
        case "home_hold", "info": return FireTVNativeRoute(path: "/v1/FireTV", action: "menu", fallbackPath: nil)
        case "guide": return FireTVNativeRoute(path: "/v1/FireTV", action: "epg", fallbackPath: nil)
        case "play_pause", "play": return FireTVNativeRoute(path: "/v1/media", action: "play", fallbackPath: "/v1/FireTV")
        case "pause", "stop": return FireTVNativeRoute(path: "/v1/media", action: "pause", fallbackPath: "/v1/FireTV")
        case "volume_up": return FireTVNativeRoute(path: "/v1/FireTV", action: "volume_up", fallbackPath: nil)
        case "volume_down": return FireTVNativeRoute(path: "/v1/FireTV", action: "volume_down", fallbackPath: nil)
        case "mute": return FireTVNativeRoute(path: "/v1/FireTV", action: "mute", fallbackPath: nil)
        case "turn_off": return FireTVNativeRoute(path: "/v1/FireTV", action: "sleep", fallbackPath: nil)
        case "turn_on": return FireTVNativeRoute(path: "/v1/FireTV", action: "wakeup", fallbackPath: nil)
        case "exit": return FireTVNativeRoute(path: "/v1/FireTV", action: "home", fallbackPath: nil)
        default: return nil
        }
    }

    static func makeMediaScanPayload(direction: String, keyActionType: String) -> [String: Any] {
        [
            "direction": direction,
            "keyAction": ["keyActionType": keyActionType]
        ]
    }

    static func mapCommandToADBKeycode(_ command: String) -> Int? {
        switch command {
        case "up": return 19           // KEYCODE_DPAD_UP
        case "down": return 20         // KEYCODE_DPAD_DOWN
        case "left": return 21         // KEYCODE_DPAD_LEFT
        case "right": return 22        // KEYCODE_DPAD_RIGHT
        case "select": return 23       // KEYCODE_DPAD_CENTER
        case "menu": return 4          // KEYCODE_BACK
        case "home": return 3          // KEYCODE_HOME
        case "home_hold": return 82    // KEYCODE_MENU
        case "play_pause": return 85   // KEYCODE_MEDIA_PLAY_PAUSE
        case "play": return 126        // KEYCODE_MEDIA_PLAY
        case "pause": return 127       // KEYCODE_MEDIA_PAUSE
        case "skip_backward": return 89 // KEYCODE_MEDIA_REWIND
        case "skip_forward": return 90  // KEYCODE_MEDIA_FAST_FORWARD
        case "volume_up": return 24    // KEYCODE_VOLUME_UP
        case "volume_down": return 25  // KEYCODE_VOLUME_DOWN
        case "mute": return 164        // KEYCODE_VOLUME_MUTE
        case "turn_off": return 223    // KEYCODE_SLEEP
        case "turn_on": return 224      // KEYCODE_WAKEUP
        case "input_source": return 178 // KEYCODE_TV_INPUT
        case "channel_up": return 166   // KEYCODE_CHANNEL_UP
        case "channel_down": return 167 // KEYCODE_CHANNEL_DOWN
        case "channel_prev": return 229 // KEYCODE_LAST_CHANNEL
        case "guide": return 172        // KEYCODE_GUIDE
        case "settings_menu": return 176 // KEYCODE_SETTINGS
        case "info": return 165         // KEYCODE_INFO
        case "exit": return 111         // KEYCODE_ESCAPE
        case "stop": return 86          // KEYCODE_MEDIA_STOP
        case "captions": return 175     // KEYCODE_CAPTIONS
        case "color_red": return 183    // KEYCODE_PROG_RED
        case "color_green": return 184  // KEYCODE_PROG_GREEN
        case "color_yellow": return 185 // KEYCODE_PROG_YELLOW
        case "color_blue": return 186   // KEYCODE_PROG_BLUE
        case "num_0": return 7
        case "num_1": return 8
        case "num_2": return 9
        case "num_3": return 10
        case "num_4": return 11
        case "num_5": return 12
        case "num_6": return 13
        case "num_7": return 14
        case "num_8": return 15
        case "num_9": return 16
        case "num_dash": return 69      // KEYCODE_MINUS
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        if useADB, let adb = adbClient {
            guard let keycode = Self.mapCommandToADBKeycode(command) else { return }
            _ = try await adb.shell("input keyevent \(keycode)")
            return
        }

        guard let token = clientToken, !token.isEmpty else {
            throw FireTVError.notPaired
        }

        // Open Fire TV Settings app directly on native Lightning API
        if command == "settings_menu" {
            try await launchApp(packageName: "com.amazon.tv.settings.v2")
            return
        }

        // Rewind & Fast Forward use /v1/media?action=scan with keyDown/keyUp JSON body
        if command == "skip_backward" || command == "skip_forward" {
            let direction = command == "skip_forward" ? "forward" : "back"
            try await sendMediaScan(direction: direction, token: token)
            return
        }

        guard let route = Self.nativeCommandRoute(for: command),
              let url = URL(string: "https://\(host):\(nativePort)\(route.path)?action=\(route.action)") else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(token, forHTTPHeaderField: "X-Client-Token")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (_, resp) = try await performNativeRequestWithWakeRetry(req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw FireTVError.notPaired
            }
            if (http.statusCode == 404 || http.statusCode == 405),
               let fallbackPath = route.fallbackPath,
               let fallbackURL = URL(string: "https://\(host):\(nativePort)\(fallbackPath)?action=\(route.action)") {
                var fallbackReq = req
                fallbackReq.url = fallbackURL
                let (_, fbResp) = try await performNativeRequestWithWakeRetry(fallbackReq)
                if let fbHttp = fbResp as? HTTPURLResponse, fbHttp.statusCode == 401 || fbHttp.statusCode == 403 {
                    throw FireTVError.notPaired
                }
            }
        }
    }

    private func sendMediaScan(direction: String, token: String) async throws {
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/media?action=scan") else { return }
        for phase in ["keyDown", "keyUp"] {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
            req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(token, forHTTPHeaderField: "X-Client-Token")
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: Self.makeMediaScanPayload(direction: direction, keyActionType: phase))
            let (_, resp) = try await performNativeRequestWithWakeRetry(req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                throw FireTVError.notPaired
            }
            if phase == "keyDown" {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    func sendText(_ text: String) async throws {
        if useADB, let adb = adbClient {
            let escaped = Self.escapeForADBShellInputText(text)
            _ = try await adb.shell("input text \"\(escaped)\"")
            return
        }

        guard let token = clientToken, !token.isEmpty else {
            throw FireTVError.notPaired
        }
        let body = try JSONSerialization.data(withJSONObject: ["text": text])
        for path in ["/v1/FireTV/text", "/v1/FireTV/keyboard"] {
            guard let url = URL(string: "https://\(host):\(nativePort)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
            req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(token, forHTTPHeaderField: "X-Client-Token")
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (_, resp) = try await performNativeRequestWithWakeRetry(req)
            if let http = resp as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw FireTVError.notPaired
                }
                if (200...299).contains(http.statusCode) {
                    return
                }
            }
        }
    }

    func sendBackspace() async throws {
        if useADB, let adb = adbClient {
            _ = try await adb.shell("input keyevent 67") // KEYCODE_DEL
        }
    }

    static func escapeForADBShellInputText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: " ", with: "%s")
    }

    // MARK: - Apps & Launching

    static let curatedFireTVApps: [TVApp] = [
        TVApp(id: "com.amazon.avod", name: "Prime Video"),
        TVApp(id: "com.netflix.ninja", name: "Netflix"),
        TVApp(id: "com.amazon.firetv.youtube", name: "YouTube"),
        TVApp(id: "com.disney.disneyplus", name: "Disney+"),
        TVApp(id: "com.apple.atve.amazon.appletv", name: "Apple TV"),
        TVApp(id: "com.hulu.plus", name: "Hulu"),
        TVApp(id: "com.wbd.stream", name: "Max"),
        TVApp(id: "com.peacocktv.peacockandroid", name: "Peacock"),
        TVApp(id: "com.cbs.ott", name: "Paramount+"),
        TVApp(id: "com.spotify.tv.android", name: "Spotify"),
        TVApp(id: "com.plexapp.android", name: "Plex"),
        TVApp(id: "com.google.android.youtube.tvunplugged", name: "YouTube TV"),
    ]

    static let knownPackageNames: [String: String] = Dictionary(
        uniqueKeysWithValues: curatedFireTVApps.map { ($0.id, $0.name) }
    )

    func fetchApps() async -> [TVApp] {
        if useADB, let adb = adbClient,
           let out = try? await adb.shell("pm list packages -3") {
            let parsed = Self.parseInstalledPackages(out)
            if !parsed.isEmpty { return parsed }
        }
        if let token = clientToken, !token.isEmpty {
            for path in ["/v1/FireTV/appsV2", "/v1/FireTV/apps"] {
                guard let url = URL(string: "https://\(host):\(nativePort)\(path)") else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
                req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
                req.setValue(token, forHTTPHeaderField: "X-Client-Token")
                if let (data, resp) = try? await performNativeRequestWithWakeRetry(req),
                   let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    let parsed = Self.parseNativeAppsJSON(data)
                    if !parsed.isEmpty { return parsed }
                }
            }
        }
        return Self.curatedFireTVApps
    }

    static func parseNativeAppsJSON(_ data: Data) -> [TVApp] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var apps: [TVApp] = []
        var seen = Set<String>()
        for entry in list {
            if let installed = entry["isInstalled"] as? Bool, !installed {
                continue
            }
            guard let appId = (entry["appId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !appId.isEmpty, !seen.contains(appId) else {
                continue
            }
            seen.insert(appId)
            let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (rawName?.isEmpty == false ? rawName! : nil)
                ?? knownPackageNames[appId]
                ?? prettifyPackageName(appId)
            let iconURL = (entry["tvIconArt"] as? String)
                ?? (entry["iconArtSmallUri"] as? String)
                ?? (entry["iconArtLargeUri"] as? String)
            let cleanIcon = (iconURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? iconURL : nil
            apps.append(TVApp(id: appId, name: displayName, iconURL: cleanIcon))
        }
        return apps
    }

    func launchApp(packageName: String) async throws {
        if useADB, let adb = adbClient {
            _ = try await adb.shell("monkey -p \(packageName) -c android.intent.category.LAUNCHER 1")
            return
        }

        guard let token = clientToken, !token.isEmpty else {
            throw FireTVError.notPaired
        }
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV/app/\(packageName)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(Self.fireTVUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(token, forHTTPHeaderField: "X-Client-Token")
        let (_, resp) = try await performNativeRequestWithWakeRetry(req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw FireTVError.notPaired
        }
    }

    // MARK: - Now Playing via ADB dumpsys

    func fetchNowPlaying() async -> NowPlayingInfo {
        guard useADB, let adb = adbClient else {
            return NowPlayingInfo(
                connected: true,
                title: nil, artist: nil, album: nil,
                mediaType: nil, deviceState: "Idle",
                position: nil, totalTime: nil,
                appName: nil, appId: nil,
                artworkBase64: nil, error: nil
            )
        }
        let mediaOut = (try? await adb.shell("dumpsys media_session")) ?? ""
        return Self.parseMediaSessionOutput(mediaOut)
    }

    // MARK: - Internal Parsers (Testable)

    static func parseInstalledPackages(_ output: String) -> [TVApp] {
        var apps: [TVApp] = []
        var seen = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("package:") else { continue }
            let pkg = String(trimmed.dropFirst("package:".count))
            guard !pkg.isEmpty, !seen.contains(pkg) else { continue }
            seen.insert(pkg)
            let display = knownPackageNames[pkg] ?? prettifyPackageName(pkg)
            apps.append(TVApp(id: pkg, name: display))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func prettifyPackageName(_ pkg: String) -> String {
        let last = pkg.split(separator: ".").last.map(String.init) ?? pkg
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    static func parseMediaSessionOutput(_ output: String) -> NowPlayingInfo {
        // Parse active MediaSession block from Android's `dumpsys media_session`
        var activePackage: String?
        var stateStr = "Idle"
        var positionSec: Int?
        var title: String?
        var artist: String?

        let lines = output.components(separatedBy: .newlines)
        var currentPkg: String?
        var foundActivePlaying = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("package="), let range = trimmed.range(of: "package=") {
                let rest = trimmed[range.upperBound...]
                let pkg = rest.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ")" }).first.map(String.init)
                if let pkg, !pkg.isEmpty {
                    currentPkg = pkg
                }
            }
            if trimmed.hasPrefix("state=PlaybackState") {
                // e.g. state=PlaybackState {state=3, position=124000, ...} (3=Playing, 2=Paused, 6=Buffering)
                let body = trimmed.range(of: "{").map { String(trimmed[$0.upperBound...]) } ?? trimmed
                if let stVal = extractInt(key: "state=", from: body) {
                    let mapped: String
                    switch stVal {
                    case 3: mapped = "Playing"
                    case 2: mapped = "Paused"
                    case 6: mapped = "Loading"
                    case 1: mapped = "Stopped"
                    default: mapped = "Idle"
                    }
                    if mapped == "Playing" || (!foundActivePlaying && (mapped == "Paused" || mapped == "Loading")) {
                        stateStr = mapped
                        activePackage = currentPkg
                        if let posMs = extractInt(key: "position=", from: body), posMs >= 0 {
                            positionSec = posMs / 1000
                        }
                        if mapped == "Playing" {
                            foundActivePlaying = true
                        }
                    }
                }
            }
            if trimmed.hasPrefix("metadata:"), let range = trimmed.range(of: "description=") {
                let desc = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                let parts = desc.components(separatedBy: ", ").filter { !$0.isEmpty && $0 != "null" }
                if !parts.isEmpty && (title == nil || activePackage == currentPkg) {
                    title = parts[0]
                    if parts.count > 1 { artist = parts[1] }
                }
            }
        }

        let appName = activePackage.map { knownPackageNames[$0] ?? prettifyPackageName($0) }
        return NowPlayingInfo(
            connected: true,
            title: title,
            artist: artist,
            album: nil,
            mediaType: "Video",
            deviceState: stateStr,
            position: positionSec,
            totalTime: nil,
            appName: appName,
            appId: activePackage,
            artworkBase64: nil,
            error: nil
        )
    }

    private static func extractInt(key: String, from text: String) -> Int? {
        guard let range = text.range(of: key) else { return nil }
        let rest = text[range.upperBound...]
        let digits = rest.prefix(while: { $0.isNumber || $0 == "-" })
        return Int(digits)
    }
}
