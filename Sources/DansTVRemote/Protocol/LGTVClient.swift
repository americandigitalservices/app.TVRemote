import Foundation

// MARK: - LG webOS Models & Errors

enum LGTVError: LocalizedError {
    case invalidURL
    case notConnected
    case pairingRejected(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid LG TV address"
        case .notConnected: return "LG TV is not connected"
        case .pairingRejected(let msg): return "LG TV pairing rejected: \(msg)"
        case .timeout: return "Timed out waiting for Accept on the LG TV screen."
        }
    }
}

struct LGDeviceInfo: Equatable {
    let id: String
    let name: String
    let modelName: String
    let os: String
    let port: UInt16
    let macAddress: String?
}

// MARK: - LG webOS SSAP WebSocket Client

actor LGTVClient {
    let host: String
    let port: UInt16

    private var session: URLSession?
    private var trustDelegate: LocalLANTrustDelegate?
    private var mainSocket: URLSessionWebSocketTask?
    private var pointerSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var nextRequestId: Int = 1
    private var pendingResponses: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var onDisconnectHandler: (@Sendable () -> Void)?
    private var intentionalDisconnect = false
    private var cachedInputs: [String] = []
    private var currentInputIndex: Int = 0
    private var isMuted: Bool = false

    private(set) var isConnected = false
    private(set) var clientKey: String?

    init(host: String, port: UInt16 = 3001) {
        self.host = host
        self.port = port
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    // MARK: - Probe & Parsers (Internal for Unit Tests)

    static func parseSSDPDescriptionXML(_ xml: String, host: String) -> LGDeviceInfo? {
        guard xml.localizedCaseInsensitiveContains("LG Electronics")
                || xml.localizedCaseInsensitiveContains("webOS")
                || xml.localizedCaseInsensitiveContains("LGE") else {
            return nil
        }
        let name = extractXMLTag("friendlyName", from: xml) ?? "LG TV"
        let model = extractXMLTag("modelName", from: xml) ?? "LG webOS TV"
        let udn = extractXMLTag("UDN", from: xml) ?? "lg-\(host)"
        return LGDeviceInfo(
            id: udn,
            name: name,
            modelName: model,
            os: "webOS",
            port: 3001,
            macAddress: nil
        )
    }

    static func probePorts(host: String, timeoutSeconds: TimeInterval = 0.9) async -> LGDeviceInfo? {
        // LG webOS listens on WSS :3001 (webOS 5+) and/or WS :3000 and upgrades to WebSocket
        for candidatePort: UInt16 in [3001, 3000] {
            if await probeWebOSHandshake(host: host, port: candidatePort, timeoutSeconds: timeoutSeconds) {
                return LGDeviceInfo(
                    id: "lg-\(host)",
                    name: "LG TV (\(host))",
                    modelName: "LG webOS TV",
                    os: "webOS",
                    port: candidatePort,
                    macAddress: nil
                )
            }
        }
        return nil
    }

    /// Verifies that `host:port` actually completes a WebSocket handshake (WSS :3001 or WS :3000)
    /// without triggering an on-screen pairing prompt.
    static func probeWebOSHandshake(host: String, port: UInt16, timeoutSeconds: TimeInterval = 1.0) async -> Bool {
        let scheme = (port == 3001) ? "wss" : "ws"
        guard let url = URL(string: "\(scheme)://\(host):\(port)/") else { return false }
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let ws = sess.webSocketTask(with: url)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            sess.invalidateAndCancel()
        }

        let upgraded: Bool = await withCheckedContinuation { cont in
            let box = LGProbeContinuationBox(cont)
            ws.sendPing { error in
                box.resume(error == nil)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                box.resume(false)
            }
        }
        return upgraded
    }

    private final class LGProbeContinuationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<Bool, Never>?

        init(_ cont: CheckedContinuation<Bool, Never>) {
            self.cont = cont
        }

        func resume(_ value: Bool) {
            lock.lock()
            let pending = cont
            cont = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    static func buildRegisterPayload(clientKey: String?) -> String {
        let permissions = [
            "LAUNCH",
            "LAUNCH_WEBAPP",
            "APP_TO_APP",
            "CLOSE",
            "TEST_OPEN",
            "TEST_PROTECTED",
            "CONTROL_AUDIO",
            "CONTROL_DISPLAY",
            "CONTROL_INPUT_JOYSTICK",
            "CONTROL_INPUT_MEDIA_RECORDING",
            "CONTROL_INPUT_MEDIA_PLAYBACK",
            "CONTROL_INPUT_TV",
            "CONTROL_POWER",
            "READ_APP_STATUS",
            "READ_CURRENT_CHANNEL",
            "READ_INPUT_DEVICE_LIST",
            "READ_NETWORK_STATE",
            "READ_RUNNING_APPS",
            "READ_TV_CHANNEL_LIST",
            "WRITE_NOTIFICATION_TOAST",
            "READ_POWER_STATE",
            "READ_COUNTRY_INFO",
            "READ_SETTINGS",
            "CONTROL_TV_SCREEN",
            "CONTROL_TV_STANBY",
            "CONTROL_FAVORITE_GROUP",
            "CONTROL_USER_INFO",
            "CHECK_BLUETOOTH_DEVICE",
            "CONTROL_BLUETOOTH",
            "CONTROL_TIMER_INFO",
            "STB_INTERNAL_CONNECTION",
            "CONTROL_RECORDING",
            "READ_RECORDING_STATE",
            "WRITE_RECORDING_LIST",
            "READ_RECORDING_LIST",
            "READ_RECORDING_SCHEDULE",
            "WRITE_RECORDING_SCHEDULE",
            "READ_STORAGE_DEVICE_LIST",
            "READ_TV_PROGRAM_INFO",
            "CONTROL_BOX_CHANNEL",
            "READ_TV_ACR_AUTH_TOKEN",
            "READ_TV_CONTENT_STATE",
            "READ_TV_CURRENT_TIME",
            "ADD_LAUNCHER_CHANNEL",
            "SET_CHANNEL_SKIP",
            "RELEASE_CHANNEL_SKIP",
            "CONTROL_CHANNEL_BLOCK",
            "DELETE_SELECT_CHANNEL",
            "CONTROL_CHANNEL_GROUP",
            "SCAN_TV_CHANNELS",
            "CONTROL_TV_POWER",
            "CONTROL_WOL",
            "READ_INSTALLED_APPS",
            "CONTROL_INPUT_TEXT",
            "CONTROL_MOUSE_AND_KEYBOARD",
        ]
        var payload: [String: Any] = [
            "forcePairing": false,
            "pairingType": "PROMPT",
            "manifest": [
                "manifestVersion": 1,
                "appVersion": "1.1",
                "permissions": permissions,
            ],
        ]
        if let clientKey, !clientKey.isEmpty {
            payload["client-key"] = clientKey
        }
        let msg: [String: Any] = [
            "type": "register",
            "id": "register_0",
            "payload": payload,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    static func makePointerButtonFrame(name: String) -> String {
        "type:button\nname:\(name)\n\n"
    }

    static func parseLaunchPoints(_ payload: [String: Any]) -> [TVApp] {
        guard let list = payload["launchPoints"] as? [[String: Any]] else { return [] }
        var apps: [TVApp] = []
        var seen = Set<String>()
        for item in list {
            guard let id = item["id"] as? String, !id.isEmpty,
                  let title = item["title"] as? String, !title.isEmpty,
                  !seen.contains(id) else {
                continue
            }
            seen.insert(id)
            let icon = item["icon"] as? String
            apps.append(TVApp(id: id, name: title, iconURL: icon))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Connect & Register

    func connect(clientKey: String?, timeoutSeconds: TimeInterval = 30.0) async throws -> String {
        disconnect()
        intentionalDisconnect = false

        // Try WSS :3001 first, falling back to WS :3000
        let portsToTry: [(UInt16, String)] = (port == 3000)
            ? [(3000, "ws"), (3001, "wss")]
            : [(3001, "wss"), (3000, "ws")]

        var lastErr: Error = LGTVError.invalidURL
        for (tryPort, scheme) in portsToTry {
            do {
                let key = try await connectSingle(scheme: scheme, port: tryPort, clientKey: clientKey, timeoutSeconds: timeoutSeconds)
                self.clientKey = key
                self.isConnected = true
                AppLog.lg.info("Connected to LG webOS TV at \(self.host, privacy: .public):\(tryPort)")
                // Open pointer input socket in background for instant D-pad keys
                Task { await self.ensurePointerSocket() }
                return key
            } catch LGTVError.pairingRejected(let reason) {
                throw LGTVError.pairingRejected(reason)
            } catch {
                lastErr = error
            }
        }
        throw lastErr
    }

    private func connectSingle(scheme: String, port: UInt16, clientKey: String?, timeoutSeconds: TimeInterval) async throws -> String {
        guard let url = URL(string: "\(scheme)://\(host):\(port)") else {
            throw LGTVError.invalidURL
        }
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeoutSeconds
        let urlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let ws = urlSession.webSocketTask(with: url)

        self.trustDelegate = delegate
        self.session = urlSession
        self.mainSocket = ws
        ws.resume()

        let regStr = Self.buildRegisterPayload(clientKey: clientKey)
        try await ws.send(.string(regStr))

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let remaining = max(0.5, deadline.timeIntervalSinceNow)
            let msg = try await receiveWithTimeout(ws: ws, seconds: remaining)
            guard let dict = Self.decodeJSON(msg),
                  let type = dict["type"] as? String else {
                continue
            }
            if type == "registered" {
                let payload = dict["payload"] as? [String: Any]
                let key = (payload?["client-key"] as? String) ?? clientKey ?? ""
                startReceiveLoop(ws: ws)
                return key
            } else if type == "error" {
                let errText = (dict["error"] as? String) ?? "Pairing rejected"
                disconnect()
                throw LGTVError.pairingRejected(errText)
            }
            // type == "response" with pairingType == "PROMPT" -> keep waiting for user to click Accept
        }
        disconnect()
        throw LGTVError.timeout
    }

    private func receiveWithTimeout(ws: URLSessionWebSocketTask, seconds: TimeInterval) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await ws.receive() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw LGTVError.timeout
            }
            guard let first = try await group.next() else { throw LGTVError.timeout }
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
                    await self?.handleIncoming(msg)
                } catch {
                    await self?.handleSocketClosed(reason: error.localizedDescription)
                    break
                }
            }
        }
    }

    private func handleIncoming(_ msg: URLSessionWebSocketTask.Message) {
        guard let dict = Self.decodeJSON(msg) else { return }
        if let id = dict["id"] as? String, let cont = pendingResponses.removeValue(forKey: id) {
            if (dict["type"] as? String) == "error" {
                cont.resume(throwing: LGTVError.pairingRejected((dict["error"] as? String) ?? "Request failed"))
            } else {
                cont.resume(returning: (dict["payload"] as? [String: Any]) ?? [:])
            }
        }
    }

    private func handleSocketClosed(reason: String) {
        guard !intentionalDisconnect else { return }
        AppLog.lg.warning("LG webOS WebSocket closed: \(reason, privacy: .public)")
        isConnected = false
        for (_, cont) in pendingResponses {
            cont.resume(throwing: LGTVError.notConnected)
        }
        pendingResponses.removeAll()
        onDisconnectHandler?()
    }

    func disconnect() {
        intentionalDisconnect = true
        isConnected = false
        receiveTask?.cancel()
        receiveTask = nil
        for (_, cont) in pendingResponses {
            cont.resume(throwing: LGTVError.notConnected)
        }
        pendingResponses.removeAll()
        pointerSocket?.cancel(with: .normalClosure, reason: nil)
        pointerSocket = nil
        mainSocket?.cancel(with: .normalClosure, reason: nil)
        mainSocket = nil
        session?.invalidateAndCancel()
        session = nil
        trustDelegate = nil
    }

    // MARK: - SSAP Requests & Pointer Input Socket

    private func sendSSAP(uri: String, payload: [String: Any]? = nil, timeoutSeconds: TimeInterval = 4.0) async throws -> [String: Any] {
        guard let ws = mainSocket, isConnected else {
            throw LGTVError.notConnected
        }
        let reqId = "req_\(nextRequestId)"
        nextRequestId += 1

        var obj: [String: Any] = [
            "id": reqId,
            "type": "request",
            "uri": uri,
        ]
        if let payload { obj["payload"] = payload }
        let data = try JSONSerialization.data(withJSONObject: obj)
        guard let str = String(data: data, encoding: .utf8) else { throw LGTVError.invalidURL }

        return try await withCheckedThrowingContinuation { cont in
            pendingResponses[reqId] = cont
            Task {
                do {
                    try await ws.send(.string(str))
                } catch {
                    self.failPendingRequest(id: reqId, error: error)
                }
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.failPendingRequest(id: reqId, error: LGTVError.timeout)
            }
        }
    }

    private func failPendingRequest(id: String, error: Error) {
        if let cont = pendingResponses.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func ensurePointerSocket() async {
        if pointerSocket != nil { return }
        guard let session, isConnected else { return }
        if let resp = try? await sendSSAP(uri: "ssap://com.webos.service.networkinput/getPointerInputSocket"),
           let socketPath = resp["socketPath"] as? String,
           let url = URL(string: socketPath) {
            let ps = session.webSocketTask(with: url)
            ps.resume()
            self.pointerSocket = ps
        }
    }

    private func sendPointerButton(_ name: String) async throws {
        if pointerSocket == nil {
            await ensurePointerSocket()
        }
        guard let ps = pointerSocket else {
            throw LGTVError.notConnected
        }
        let frame = Self.makePointerButtonFrame(name: name)
        do {
            try await ps.send(.string(frame))
        } catch {
            // Re-acquire pointer socket once on drop
            pointerSocket?.cancel(with: .goingAway, reason: nil)
            pointerSocket = nil
            await ensurePointerSocket()
            try await pointerSocket?.send(.string(frame))
        }
    }

    // MARK: - Commands, Typing, Apps & Inputs

    func sendCommand(_ command: String) async throws {
        switch command {
        case "up": try await sendPointerButton("UP")
        case "down": try await sendPointerButton("DOWN")
        case "left": try await sendPointerButton("LEFT")
        case "right": try await sendPointerButton("RIGHT")
        case "select": try await sendPointerButton("ENTER")
        case "menu": try await sendPointerButton("BACK")
        case "home": try await sendPointerButton("HOME")
        case "home_hold": try await sendPointerButton("MENU")
        case "play_pause": try await sendPointerButton("PLAY")
        case "play": _ = try await sendSSAP(uri: "ssap://media.controls/play")
        case "pause": _ = try await sendSSAP(uri: "ssap://media.controls/pause")
        case "skip_backward": _ = try await sendSSAP(uri: "ssap://media.controls/rewind")
        case "skip_forward": _ = try await sendSSAP(uri: "ssap://media.controls/fastForward")
        case "volume_up": _ = try await sendSSAP(uri: "ssap://audio/volumeUp")
        case "volume_down": _ = try await sendSSAP(uri: "ssap://audio/volumeDown")
        case "mute":
            isMuted.toggle()
            _ = try await sendSSAP(uri: "ssap://audio/setMute", payload: ["mute": isMuted])
        case "turn_off":
            _ = try await sendSSAP(uri: "ssap://system/turnOff")
        case "input_source":
            try await cycleExternalInput()
        case "channel_up": _ = try await sendSSAP(uri: "ssap://tv/channelUp")
        case "channel_down": _ = try await sendSSAP(uri: "ssap://tv/channelDown")
        case "channel_prev": try await sendPointerButton("BACK")
        case "guide": try await sendPointerButton("GUIDE")
        case "settings_menu": try await sendPointerButton("MENU")
        case "info": try await sendPointerButton("INFO")
        case "exit": try await sendPointerButton("EXIT")
        case "stop": _ = try await sendSSAP(uri: "ssap://media.controls/stop")
        case "captions": try await sendPointerButton("CC")
        case "color_red": try await sendPointerButton("RED")
        case "color_green": try await sendPointerButton("GREEN")
        case "color_yellow": try await sendPointerButton("YELLOW")
        case "color_blue": try await sendPointerButton("BLUE")
        case "num_0": try await sendPointerButton("0")
        case "num_1": try await sendPointerButton("1")
        case "num_2": try await sendPointerButton("2")
        case "num_3": try await sendPointerButton("3")
        case "num_4": try await sendPointerButton("4")
        case "num_5": try await sendPointerButton("5")
        case "num_6": try await sendPointerButton("6")
        case "num_7": try await sendPointerButton("7")
        case "num_8": try await sendPointerButton("8")
        case "num_9": try await sendPointerButton("9")
        case "num_dash": try await sendPointerButton("DASH")
        case "search": try await sendPointerButton("SEARCH")
        case "aspect_ratio": try await sendPointerButton("ASPECT_RATIO")
        default: break
        }
    }

    private func cycleExternalInput() async throws {
        if cachedInputs.isEmpty {
            if let resp = try? await sendSSAP(uri: "ssap://tv/getExternalInputList"),
               let devices = resp["devices"] as? [[String: Any]] {
                cachedInputs = devices.compactMap { $0["id"] as? String }
            }
        }
        guard !cachedInputs.isEmpty else {
            try await sendPointerButton("MENU")
            return
        }
        currentInputIndex = (currentInputIndex + 1) % cachedInputs.count
        let nextId = cachedInputs[currentInputIndex]
        _ = try await sendSSAP(uri: "ssap://tv/switchInput", payload: ["inputId": nextId])
    }

    func sendText(_ text: String) async throws {
        _ = try await sendSSAP(
            uri: "ssap://com.webos.service.ime/insertText",
            payload: ["text": text, "replace": 0]
        )
    }

    func sendBackspace(count: Int = 1) async throws {
        _ = try await sendSSAP(
            uri: "ssap://com.webos.service.ime/deleteCharacters",
            payload: ["count": count]
        )
    }

    func fetchApps() async -> [TVApp] {
        if let resp = try? await sendSSAP(uri: "ssap://com.webos.applicationManager/listLaunchPoints", timeoutSeconds: 4.0) {
            let apps = Self.parseLaunchPoints(resp)
            if !apps.isEmpty { return apps }
        }
        return [
            TVApp(id: "netflix", name: "Netflix"),
            TVApp(id: "youtube.leanback.v4", name: "YouTube"),
            TVApp(id: "amazon", name: "Prime Video"),
            TVApp(id: "com.disney.disneyplus-prod", name: "Disney+"),
            TVApp(id: "com.apple.appletv", name: "Apple TV"),
            TVApp(id: "hulu", name: "Hulu"),
            TVApp(id: "com.hbo.hbomax", name: "Max"),
            TVApp(id: "spotify-beehive", name: "Spotify"),
        ]
    }

    func launchApp(appId: String) async throws {
        _ = try await sendSSAP(uri: "ssap://system.launcher/launch", payload: ["id": appId])
    }

    // MARK: - Helpers

    private static func decodeJSON(_ msg: URLSessionWebSocketTask.Message) -> [String: Any]? {
        let data: Data
        switch msg {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>"),
              let endRange = xml.range(of: "</\(tag)>", range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}
