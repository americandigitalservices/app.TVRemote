import Foundation
import Darwin

// MARK: - Shared LAN Self-Signed TLS Delegate

/// Trusts self-signed certificates strictly for local private-network (RFC1918 / .local) TVs.
final class LocalLANTrustDelegate: NSObject, URLSessionDelegate {
    static func isPrivateLANHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") || host == "localhost" || host == "127.0.0.1" {
            return true
        }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("169.254.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count == 4, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           Self.isPrivateLANHost(challenge.protectionSpace.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

// MARK: - Samsung TV Errors & Device Info

enum SamsungTVError: LocalizedError {
    case invalidURL
    case notConnected
    case authorizationDenied
    case authorizationTimeout
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid Samsung TV address"
        case .notConnected:
            return "Samsung TV is not connected"
        case .authorizationDenied:
            return "Samsung TV denied remote access — choose Allow on the TV screen."
        case .authorizationTimeout:
            return "Timed out waiting for Allow confirmation on the Samsung TV."
        case .invalidResponse(let msg):
            return "Samsung TV error: \(msg)"
        }
    }
}

struct SamsungDeviceInfo: Equatable {
    let id: String
    let name: String
    let modelName: String
    let os: String
    let wifiMac: String?
    let powerState: String?
    let tokenAuthSupport: Bool
    let isLegacyEncrypted: Bool

    static func parseDeviceInfoJSON(_ data: Data) -> SamsungDeviceInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let device = root["device"] as? [String: Any] ?? [:]
        let typeStr = (device["type"] as? String) ?? (root["type"] as? String) ?? ""
        let osStr = (device["OS"] as? String) ?? ""
        guard typeStr.localizedCaseInsensitiveContains("Samsung")
                || osStr.localizedCaseInsensitiveContains("Tizen")
                || (device["description"] as? String)?.localizedCaseInsensitiveContains("Samsung") == true else {
            return nil
        }

        let rawId = (device["id"] as? String)
            ?? (root["id"] as? String)
            ?? (device["udn"] as? String)
            ?? (device["wifiMac"] as? String)
            ?? ""
        guard !rawId.isEmpty else { return nil }

        let name = (device["name"] as? String) ?? (root["name"] as? String) ?? "Samsung TV"
        let model = (device["modelName"] as? String) ?? (device["model"] as? String) ?? "Samsung Smart TV"
        let modelCode = (device["model"] as? String) ?? ""
        let msfVersion = (device["msfVersion"] as? String) ?? (root["version"] as? String) ?? ""
        let tokenAuth = (device["TokenAuthSupport"] as? String)?.lowercased() == "true"
            || (device["TokenAuthSupport"] as? Bool) == true
        let isLegacyHJ = !tokenAuth
            && !osStr.localizedCaseInsensitiveContains("Tizen")
            && (modelCode.hasPrefix("14_") || modelCode.hasPrefix("15_") || msfVersion.hasPrefix("2.0."))
        let os = osStr.isEmpty ? (isLegacyHJ ? "Orsay (SmartView)" : "Tizen") : osStr
        let mac = (device["wifiMac"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.extractMACFromUUID(rawId)
        let powerState = device["PowerState"] as? String

        return SamsungDeviceInfo(
            id: rawId,
            name: name,
            modelName: model,
            os: os,
            wifiMac: mac,
            powerState: powerState,
            tokenAuthSupport: tokenAuth,
            isLegacyEncrypted: isLegacyHJ
        )
    }

    /// Extracts a Wake-on-LAN MAC address from a Samsung UUID whose final 12 hex digits encode the NIC MAC.
    private static func extractMACFromUUID(_ uuid: String) -> String? {
        let stripped = uuid.replacingOccurrences(of: "uuid:", with: "")
        guard let lastSegment = stripped.split(separator: "-").last, lastSegment.count == 12 else {
            return nil
        }
        let hex = String(lastSegment)
        guard hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        var pairs: [String] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            pairs.append(String(hex[idx..<next]))
            idx = next
        }
        return pairs.joined(separator: ":")
    }
}

// MARK: - Samsung Tizen WebSocket Client

actor SamsungTVClient {
    let host: String
    let port: UInt16

    private var session: URLSession?
    private var trustDelegate: LocalLANTrustDelegate?
    private var webSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pendingAppsContinuation: CheckedContinuation<[TVApp], Never>?
    private var appTypeById: [String: Int] = [:]
    private var onDisconnectHandler: (@Sendable () -> Void)?
    private var onTokenUpdatedHandler: (@Sendable (String) -> Void)?
    private var intentionalDisconnect = false

    private(set) var isConnected = false
    private(set) var authToken: String?

    init(host: String, port: UInt16 = 8002) {
        self.host = host
        self.port = port
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    func setTokenUpdatedHandler(_ handler: @escaping @Sendable (String) -> Void) {
        self.onTokenUpdatedHandler = handler
    }

    // MARK: - Probe (HTTP :8001/api/v2/)

    static func probeDeviceInfo(host: String, port: UInt16 = 8001, timeoutSeconds: TimeInterval = 1.5) async -> SamsungDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/api/v2/") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let parsed = SamsungDeviceInfo.parseDeviceInfoJSON(data) else { return nil }
            if !parsed.isLegacyEncrypted && !parsed.tokenAuthSupport && !parsed.os.localizedCaseInsensitiveContains("Tizen") {
                if await SamsungEncryptedClient.probeLegacySocketIO(host: host, timeoutSeconds: min(1.0, timeoutSeconds)) {
                    return SamsungDeviceInfo(
                        id: parsed.id,
                        name: parsed.name,
                        modelName: parsed.modelName,
                        os: "Orsay (SmartView)",
                        wifiMac: parsed.wifiMac,
                        powerState: parsed.powerState,
                        tokenAuthSupport: false,
                        isLegacyEncrypted: true
                    )
                }
            }
            return parsed
        } catch {
            return nil
        }
    }

    // MARK: - Connect & Token Handshake

    func connect(token: String?, useTLS: Bool = true, timeoutSeconds: TimeInterval = 25.0) async throws -> String? {
        disconnect()
        intentionalDisconnect = false

        let clientName = Data("Dan's TV Remote".utf8).base64EncodedString()
        let scheme = useTLS ? "wss" : "ws"
        let wsPort: UInt16 = useTLS ? port : 8001
        var urlStr = "\(scheme)://\(host):\(wsPort)/api/v2/channels/samsung.remote.control?name=\(clientName)"
        if let token, !token.isEmpty {
            urlStr += "&token=\(token)"
        }
        guard let url = URL(string: urlStr) else {
            throw SamsungTVError.invalidURL
        }

        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeoutSeconds
        let urlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let ws = urlSession.webSocketTask(with: url)

        self.trustDelegate = delegate
        self.session = urlSession
        self.webSocket = ws
        ws.resume()

        // Wait for ms.channel.connect / unauthorized / timeout (with explicit timeout guard)
        let receivedToken = try await waitForHandshake(ws: ws, existingToken: token, timeoutSeconds: timeoutSeconds)
        self.authToken = receivedToken ?? token
        self.isConnected = true
        if let newTok = receivedToken, !newTok.isEmpty, newTok != token {
            onTokenUpdatedHandler?(newTok)
        }
        AppLog.samsung.info("Connected to Samsung TV at \(self.host, privacy: .public)")

        startReceiveLoop(ws: ws)
        return self.authToken
    }

    private func waitForHandshake(
        ws: URLSessionWebSocketTask,
        existingToken: String?,
        timeoutSeconds: TimeInterval
    ) async throws -> String? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let remaining = max(0.5, deadline.timeIntervalSinceNow)
            let msg = try await receiveMessageWithTimeout(ws: ws, seconds: remaining)
            guard let dict = Self.decodeJSONMessage(msg),
                  let event = dict["event"] as? String else {
                continue
            }
            if event == "ms.channel.connect" {
                let data = dict["data"] as? [String: Any]
                let newToken = data?["token"] as? String
                return newToken ?? existingToken
            } else if event == "ms.channel.unauthorized" {
                disconnect()
                throw SamsungTVError.authorizationDenied
            } else if event == "ms.channel.timeOut" {
                disconnect()
                throw SamsungTVError.authorizationTimeout
            }
        }
        disconnect()
        throw SamsungTVError.authorizationTimeout
    }

    private func receiveMessageWithTimeout(
        ws: URLSessionWebSocketTask,
        seconds: TimeInterval
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask {
                try await ws.receive()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SamsungTVError.authorizationTimeout
            }
            guard let first = try await group.next() else {
                throw SamsungTVError.authorizationTimeout
            }
            group.cancelAll()
            return first
        }
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await ws.receive()
                    await self?.handleIncomingMessage(msg)
                } catch {
                    await self?.handleSocketClosed(reason: error.localizedDescription)
                    break
                }
            }
        }
    }

    private func handleIncomingMessage(_ message: URLSessionWebSocketTask.Message) {
        guard let dict = Self.decodeJSONMessage(message),
              let event = dict["event"] as? String else {
            return
        }
        if event == "ed.installedApp.get" {
            let parsed = Self.parseInstalledAppsWithTypes(dict)
            for (id, appType) in parsed.appTypes {
                appTypeById[id] = appType
            }
            if let cont = pendingAppsContinuation {
                pendingAppsContinuation = nil
                cont.resume(returning: parsed.apps)
            }
        } else if event == "ms.channel.connect",
                  let data = dict["data"] as? [String: Any],
                  let tok = data["token"] as? String, !tok.isEmpty {
            authToken = tok
            onTokenUpdatedHandler?(tok)
        }
    }

    private func handleSocketClosed(reason: String) {
        guard !intentionalDisconnect else { return }
        AppLog.samsung.warning("Samsung TV WebSocket closed: \(reason, privacy: .public)")
        isConnected = false
        if let cont = pendingAppsContinuation {
            pendingAppsContinuation = nil
            cont.resume(returning: [])
        }
        onDisconnectHandler?()
    }

    func disconnect() {
        intentionalDisconnect = true
        isConnected = false
        receiveTask?.cancel()
        receiveTask = nil
        if let cont = pendingAppsContinuation {
            pendingAppsContinuation = nil
            cont.resume(returning: [])
        }
        webSocket?.cancel(with: .normalClosure, reason: nil)
        webSocket = nil
        session?.invalidateAndCancel()
        session = nil
        trustDelegate = nil
    }

    // MARK: - Key & Command Sending

    static func makeKeyPayload(key: String, cmd: String = "Click") -> String {
        let obj: [String: Any] = [
            "method": "ms.remote.control",
            "params": [
                "Cmd": cmd,
                "DataOfCmd": key,
                "Option": "false",
                "TypeOfRemote": "SendRemoteKey",
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    static func mapCommandToKey(_ command: String) -> String? {
        switch command {
        case "up": return "KEY_UP"
        case "down": return "KEY_DOWN"
        case "left": return "KEY_LEFT"
        case "right": return "KEY_RIGHT"
        case "select": return "KEY_ENTER"
        case "menu": return "KEY_RETURN"
        case "home": return "KEY_HOME"
        case "home_hold": return "KEY_MENU"
        case "play_pause": return "KEY_PLAY_PAUSE"
        case "play": return "KEY_PLAY"
        case "pause": return "KEY_PAUSE"
        case "skip_backward": return "KEY_REWIND"
        case "skip_forward": return "KEY_FF"
        case "volume_up": return "KEY_VOLUP"
        case "volume_down": return "KEY_VOLDOWN"
        case "mute": return "KEY_MUTE"
        case "turn_off": return "KEY_POWER"
        case "turn_on": return "KEY_POWER"
        case "input_source": return "KEY_SOURCE"
        case "channel_up": return "KEY_CHUP"
        case "channel_down": return "KEY_CHDOWN"
        case "channel_prev": return "KEY_PRECH"
        case "guide": return "KEY_GUIDE"
        case "settings_menu": return "KEY_MENU"
        case "info": return "KEY_INFO"
        case "exit": return "KEY_EXIT"
        case "stop": return "KEY_STOP"
        case "captions": return "KEY_CAPTION"
        case "tools": return "KEY_TOOLS"
        case "hdmi1": return "KEY_HDMI1"
        case "hdmi2": return "KEY_HDMI2"
        case "hdmi3": return "KEY_HDMI3"
        case "hdmi4": return "KEY_HDMI4"
        case "tv_tuner": return "KEY_TV"
        case "color_red": return "KEY_RED"
        case "color_green": return "KEY_GREEN"
        case "color_yellow": return "KEY_YELLOW"
        case "color_blue": return "KEY_BLUE"
        case "num_0": return "KEY_0"
        case "num_1": return "KEY_1"
        case "num_2": return "KEY_2"
        case "num_3": return "KEY_3"
        case "num_4": return "KEY_4"
        case "num_5": return "KEY_5"
        case "num_6": return "KEY_6"
        case "num_7": return "KEY_7"
        case "num_8": return "KEY_8"
        case "num_9": return "KEY_9"
        case "num_dash": return "KEY_MINUS"
        case "search": return "KEY_SEARCH"
        case "aspect_ratio": return "KEY_PICTURE_SIZE"
        case "sleep_timer": return "KEY_SLEEP"
        default: return nil
        }
    }

    func sendKey(_ key: String, cmd: String = "Click") async throws {
        guard let ws = webSocket, isConnected else {
            throw SamsungTVError.notConnected
        }
        let payload = Self.makeKeyPayload(key: key, cmd: cmd)
        try await ws.send(.string(payload))
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await sendKey(key)
    }

    func sendText(_ text: String) async throws {
        guard let ws = webSocket, isConnected else {
            throw SamsungTVError.notConnected
        }
        let encoded = Data(text.utf8).base64EncodedString()
        let obj: [String: Any] = [
            "method": "ms.remote.control",
            "params": [
                "Cmd": encoded,
                "DataOfCmd": "base64",
                "TypeOfRemote": "SendInputString",
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let str = String(data: data, encoding: .utf8) {
            try await ws.send(.string(str))
        }
        let endObj: [String: Any] = [
            "method": "ms.remote.control",
            "params": [
                "TypeOfRemote": "SendInputEnd",
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: endObj),
           let str = String(data: data, encoding: .utf8) {
            try await ws.send(.string(str))
        }
    }

    // MARK: - Installed Apps & Launching

    static let curatedSamsungApps: [TVApp] = [
        TVApp(id: "111299001912", name: "YouTube"),
        TVApp(id: "3201907018807", name: "Netflix"),
        TVApp(id: "3201910019365", name: "Prime Video"),
        TVApp(id: "3201901017640", name: "Disney+"),
        TVApp(id: "3201807016597", name: "Apple TV"),
        TVApp(id: "3201601007625", name: "Hulu"),
        TVApp(id: "3202301029760", name: "Max"),
        TVApp(id: "3201606009684", name: "Spotify"),
        TVApp(id: "3201908019041", name: "Peacock"),
        TVApp(id: "3201710014981", name: "Paramount+"),
        TVApp(id: "3201512006963", name: "Plex"),
        TVApp(id: "3201611010983", name: "YouTube TV"),
    ]

    /// Known alternate Samsung Tizen app IDs across 2016–2026 models & regional firmwares (e.g. TU690T).
    private static let alternateAppIdsMap: [String: [String]] = [
        "3201907018807": ["11101200001", "org.tizen.netflix-app"],
        "11101200001": ["3201907018807", "org.tizen.netflix-app"],
        "111299001912": ["9Ur5IzDKqV.TizenYouTube"],
        "9Ur5IzDKqV.TizenYouTube": ["111299001912"],
        "3201910019365": ["3201512006785"],
        "3201512006785": ["3201910019365"],
        "3202301029760": ["3201601007230"],
        "3201601007230": ["3202301029760"],
        "3201901017640": ["MCmYXNxgcu.DisneyPlus"],
        "3201807016597": ["org.tizen.appletv"],
    ]

    static func candidateAppIds(for appId: String) -> [String] {
        var ids = [appId]
        for alt in alternateAppIdsMap[appId] ?? [] where !ids.contains(alt) {
            ids.append(alt)
        }
        return ids
    }

    static func actionType(forAppType appType: Int?) -> String {
        switch appType {
        case 2: return "DEEP_LINK"
        case 4: return "NATIVE_LAUNCH"
        default: return "DEEP_LINK"
        }
    }

    static func makeLaunchPayload(appId: String, actionType: String = "DEEP_LINK") -> String {
        let payload: [String: Any] = [
            "method": "ms.channel.emit",
            "params": [
                "event": "ed.apps.launch",
                "to": "host",
                "data": [
                    "appId": appId,
                    "action_type": actionType,
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    func fetchApps() async -> [TVApp] {
        if let ws = webSocket, isConnected {
            let req: [String: Any] = [
                "method": "ms.channel.emit",
                "params": [
                    "event": "ed.installedApp.get",
                    "to": "host",
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: req),
               let str = String(data: data, encoding: .utf8) {
                let liveApps: [TVApp] = await withCheckedContinuation { cont in
                    self.pendingAppsContinuation = cont
                    Task {
                        try? await ws.send(.string(str))
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        self.timeoutPendingApps()
                    }
                }
                if !liveApps.isEmpty {
                    return liveApps
                }
            }
        }

        // Probe curated apps + alternate IDs via REST GET :8001/:8002 for TVs (e.g. TU690T)
        // whose firmware blocks or returns empty for WebSocket ed.installedApp.get.
        let probed = await probeInstalledCuratedApps()
        return probed.isEmpty ? Self.curatedSamsungApps : probed
    }

    private func probeInstalledCuratedApps() async -> [TVApp] {
        let host = self.host
        return await withTaskGroup(of: (Int, TVApp?).self) { group in
            for (idx, app) in Self.curatedSamsungApps.enumerated() {
                group.addTask {
                    for candidateId in Self.candidateAppIds(for: app.id) {
                        if await Self.isAppInstalledViaRest(host: host, appId: candidateId) {
                            return (idx, TVApp(id: candidateId, name: app.name))
                        }
                    }
                    return (idx, nil)
                }
            }
            var found: [(Int, TVApp)] = []
            for await (idx, app) in group {
                if let app { found.append((idx, app)) }
            }
            return found.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private static func isAppInstalledViaRest(host: String, appId: String) async -> Bool {
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.0
        config.timeoutIntervalForResource = 2.5
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for urlStr in ["http://\(host):8001/api/v2/applications/\(appId)", "https://\(host):8002/api/v2/applications/\(appId)"] {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                return true
            }
        }
        return false
    }

    private static func launchViaRest(host: String, appId: String) async -> Bool {
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 3.5
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        for urlStr in ["http://\(host):8001/api/v2/applications/\(appId)", "https://\(host):8002/api/v2/applications/\(appId)"] {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = Data()
            req.setValue("0", forHTTPHeaderField: "Content-Length")
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                return true
            }
        }
        return false
    }

    private func timeoutPendingApps() {
        if let cont = pendingAppsContinuation {
            pendingAppsContinuation = nil
            cont.resume(returning: [])
        }
    }

    func launchApp(appId: String) async throws {
        // Primary: SmartView REST POST to :8001 (and :8002 HTTPS fallback) across primary + alternate Tizen IDs
        for candidate in Self.candidateAppIds(for: appId) {
            if await Self.launchViaRest(host: host, appId: candidate) {
                return
            }
        }

        // Fallback: WebSocket ed.apps.launch using TV-reported app_type (DEEP_LINK vs NATIVE_LAUNCH)
        guard let ws = webSocket, isConnected else {
            throw SamsungTVError.notConnected
        }
        if let knownType = appTypeById[appId] {
            let str = Self.makeLaunchPayload(appId: appId, actionType: Self.actionType(forAppType: knownType))
            if !str.isEmpty {
                try await ws.send(.string(str))
            }
        } else {
            for actionType in ["DEEP_LINK", "NATIVE_LAUNCH"] {
                let str = Self.makeLaunchPayload(appId: appId, actionType: actionType)
                if !str.isEmpty {
                    try await ws.send(.string(str))
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    // MARK: - Wake-on-LAN

    static func buildWakeOnLANPacket(macAddress: String) -> Data? {
        let hexParts = macAddress
            .replacingOccurrences(of: "-", with: ":")
            .split(separator: ":")
        guard hexParts.count == 6 else { return nil }
        var macBytes: [UInt8] = []
        macBytes.reserveCapacity(6)
        for part in hexParts {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else { return nil }
            macBytes.append(byte)
        }
        var packet = Data(repeating: 0xFF, count: 6)
        packet.reserveCapacity(102)
        for _ in 0..<16 {
            packet.append(contentsOf: macBytes)
        }
        return packet
    }

    static func sendWakeOnLAN(macAddress: String, host: String? = nil) {
        guard let packet = buildWakeOnLANPacket(macAddress: macAddress) else { return }
        var targets = ["255.255.255.255"]
        if let host {
            let parts = host.split(separator: ".")
            if parts.count == 4 {
                targets.append("\(parts[0]).\(parts[1]).\(parts[2]).255")
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var broadcast: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))

            for target in targets {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = UInt16(9).bigEndian
                inet_pton(AF_INET, target, &addr.sin_addr)

                for _ in 0..<3 {
                    packet.withUnsafeBytes { raw in
                        withUnsafePointer(to: &addr) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                _ = sendto(fd, raw.baseAddress, packet.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                    usleep(40_000)
                }
            }
        }
    }

    // MARK: - Helpers

    private static func decodeJSONMessage(_ msg: URLSessionWebSocketTask.Message) -> [String: Any]? {
        let data: Data
        switch msg {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func parseInstalledAppsWithTypes(_ dict: [String: Any]) -> (apps: [TVApp], appTypes: [String: Int]) {
        guard let data = dict["data"] as? [String: Any],
              let list = data["data"] as? [[String: Any]] else {
            return ([], [:])
        }
        var apps: [TVApp] = []
        var appTypes: [String: Int] = [:]
        var seen = Set<String>()
        for entry in list {
            guard let appId = entry["appId"] as? String, !appId.isEmpty,
                  let name = entry["name"] as? String, !name.isEmpty,
                  !seen.contains(appId) else {
                continue
            }
            seen.insert(appId)
            if let appType = entry["app_type"] as? Int {
                appTypes[appId] = appType
            }
            apps.append(TVApp(id: appId, name: name))
        }
        return (apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }, appTypes)
    }

    private static func parseInstalledApps(_ dict: [String: Any]) -> [TVApp] {
        parseInstalledAppsWithTypes(dict).apps
    }
}
