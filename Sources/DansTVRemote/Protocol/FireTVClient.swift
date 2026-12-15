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
    let adbAvailable: Bool
}

// MARK: - Unified Amazon Fire TV Client (Native PIN HTTPS + Optional Pure-Swift ADB)

actor FireTVClient {
    let host: String
    let nativePort: UInt16
    let adbPort: UInt16

    private static let fireTVApiKey = "0987654321"

    private let session: URLSession
    private let trustDelegate: LocalLANTrustDelegate
    private var clientToken: String?
    private var adbClient: ADBClient?
    private(set) var useADB: Bool = false

    init(host: String, nativePort: UInt16 = 8080, adbPort: UInt16 = 5555) {
        self.host = host
        self.nativePort = nativePort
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

    // MARK: - Discovery Probe

    static func probeDeviceInfo(host: String, timeoutSeconds: TimeInterval = 1.5) async -> FireTVDeviceInfo? {
        // Check Fire TV HTTPS remote endpoint (:8080) and ADB (:5555) in parallel
        async let nativeCheck = probeNativeEndpoint(host: host, port: 8080, timeoutSeconds: timeoutSeconds)
        async let dialCheck = probeDIALEndpoint(host: host, timeoutSeconds: timeoutSeconds)
        async let adbCheck = ADBClient.probePort(host: host, port: 5555, timeoutSeconds: min(0.8, timeoutSeconds))

        let (nativeInfo, dialInfo, adbOpen) = await (nativeCheck, dialCheck, adbCheck)

        if let info = nativeInfo {
            return FireTVDeviceInfo(
                id: info.id,
                name: info.name,
                model: info.model,
                os: "Fire OS",
                nativePort: 8080,
                adbAvailable: adbOpen
            )
        }
        if let dial = dialInfo {
            return FireTVDeviceInfo(
                id: dial.id,
                name: dial.name,
                model: dial.model,
                os: "Fire OS",
                nativePort: 8080,
                adbAvailable: adbOpen
            )
        }
        if adbOpen {
            // Only report bare ADB host if it responds to Amazon DIAL or was explicitly probed
            return FireTVDeviceInfo(
                id: "firetv-adb-\(host)",
                name: "Fire TV (\(host))",
                model: "Fire TV (ADB)",
                os: "Fire OS",
                nativePort: 8080,
                adbAvailable: true
            )
        }
        return nil
    }

    private static func probeNativeEndpoint(host: String, port: UInt16, timeoutSeconds: TimeInterval) async -> (id: String, name: String, model: String)? {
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
        do {
            let (data, resp) = try await probeSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            // Fire TV WhisperPlay HTTPS responds 200, 401, or 403 on /v1/FireTV
            guard http.statusCode == 200 || http.statusCode == 401 || http.statusCode == 403 else {
                return nil
            }
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let name = (dict["friendlyName"] as? String) ?? (dict["name"] as? String) ?? "Fire TV"
                let id = (dict["deviceId"] as? String) ?? (dict["dsn"] as? String) ?? "firetv-\(host)"
                let model = (dict["model"] as? String) ?? "Amazon Fire TV"
                return (id, name, model)
            }
            return ("firetv-\(host)", "Fire TV (\(host))", "Amazon Fire TV")
        } catch {
            return nil
        }
    }

    private static func probeDIALEndpoint(host: String, timeoutSeconds: TimeInterval) async -> (id: String, name: String, model: String)? {
        let ports: [UInt16] = [60000, 8008]
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        for port in ports {
            guard let url = URL(string: "http://\(host):\(port)/upnp/dev/desc.xml") else { continue }
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let text = String(decoding: data, as: UTF8.self)
                if text.localizedCaseInsensitiveContains("Amazon") || text.localizedCaseInsensitiveContains("Fire TV") || text.localizedCaseInsensitiveContains("AFT") {
                    let name = extractXMLTag("friendlyName", from: text) ?? "Fire TV"
                    let model = extractXMLTag("modelName", from: text) ?? "Amazon Fire TV"
                    let udn = extractXMLTag("UDN", from: text) ?? "firetv-\(host)"
                    return (udn, name, model)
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

    /// Displays the 4-digit pairing PIN on the Fire TV screen (no Developer Options required).
    func startNativePairing() async throws {
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV/pin/display") else {
            throw FireTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["friendlyName": "Dan's TV Remote"]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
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
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["pin": pin]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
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
        switch command {
        case "up": return "dpad_up"
        case "down": return "dpad_down"
        case "left": return "dpad_left"
        case "right": return "dpad_right"
        case "select": return "select"
        case "menu": return "back"
        case "home": return "home"
        case "home_hold": return "menu"
        case "play_pause", "play", "pause": return "play"
        case "skip_backward": return "rewind"
        case "skip_forward": return "fast_forward"
        case "volume_up": return "volume_up"
        case "volume_down": return "volume_down"
        case "mute": return "mute"
        case "turn_off": return "sleep"
        case "turn_on": return "wakeup"
        case "input_source": return "input"
        case "settings_menu", "info": return "menu"
        case "exit": return "home"
        default: return nil
        }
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
        guard let action = Self.mapCommandToNativeAction(command),
              let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV?action=\(action)") else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(token, forHTTPHeaderField: "X-Client-Token")
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw FireTVError.notPaired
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
        guard let url = URL(string: "https://\(host):\(nativePort)/v1/FireTV/text") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Self.fireTVApiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue(token, forHTTPHeaderField: "X-Client-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": text])
        _ = try await session.data(for: req)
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
        return Self.curatedFireTVApps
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
        req.setValue(token, forHTTPHeaderField: "X-Client-Token")
        _ = try await session.data(for: req)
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
