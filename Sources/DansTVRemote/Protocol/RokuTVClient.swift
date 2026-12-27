import Foundation
import CryptoKit

// MARK: - Roku Errors & Models

enum RokuTVError: LocalizedError, Equatable {
    case limitedMode
    case authenticationFailed(String)
    case commandFailed(String)
    case httpError(Int)
    case notConnected

    var errorDescription: String? {
        switch self {
        case .limitedMode:
            return "Roku is in Limited Mode. On your Roku, open Settings → System → Advanced system settings → Control by mobile apps → Network access → Enabled."
        case .authenticationFailed(let reason):
            return "Roku ECP-2 authentication failed: \(reason)"
        case .commandFailed(let reason):
            return "Roku command failed: \(reason)"
        case .httpError(let status):
            return "Roku ECP returned HTTP \(status)."
        case .notConnected:
            return "Not connected to Roku."
        }
    }
}

struct RokuDeviceInfo: Equatable {
    let id: String
    let name: String
    let modelName: String
    let softwareVersion: String
    let isTV: Bool
    let ecpMode: String?
}

struct RokuMediaState: Equatable {
    let state: String // "play", "pause", "buffer", "stop", "close", "none"
    let positionSec: Int?
    let durationSec: Int?
    let pluginId: String?
    let pluginName: String?
}

// MARK: - Simple XML Parsers for Roku ECP Responses

private final class FlatXMLTagParser: NSObject, XMLParserDelegate {
    private var currentTag = ""
    private var currentValue = ""
    private(set) var values: [String: String] = [:]

    func parse(_ data: Data) -> [String: String] {
        values.removeAll()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return values
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentTag = elementName
        currentValue = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentValue += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            values[elementName] = trimmed
        }
        currentTag = ""
        currentValue = ""
    }
}

private final class RokuAppsXMLParser: NSObject, XMLParserDelegate {
    private var currentId: String?
    private var currentName = ""
    private(set) var apps: [(id: String, name: String)] = []

    func parse(_ data: Data) -> [(id: String, name: String)] {
        apps.removeAll()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return apps
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "app" {
            currentId = attributeDict["id"]
            currentName = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentId != nil {
            currentName += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "app", let id = currentId, !id.isEmpty {
            let trimmed = currentName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                apps.append((id: id, name: trimmed))
            }
            currentId = nil
            currentName = ""
        }
    }
}

private final class RokuMediaPlayerXMLParser: NSObject, XMLParserDelegate {
    private var state = "none"
    private var pluginId: String?
    private var pluginName: String?
    private var currentTag = ""
    private var currentValue = ""
    private var positionMs: Int?
    private var durationMs: Int?

    func parse(_ data: Data) -> RokuMediaState {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return RokuMediaState(
            state: state,
            positionSec: positionMs.map { $0 / 1000 },
            durationSec: durationMs.map { $0 / 1000 },
            pluginId: pluginId,
            pluginName: pluginName
        )
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentTag = elementName
        currentValue = ""
        if elementName == "player" {
            state = (attributeDict["state"] ?? "none").lowercased()
        } else if elementName == "plugin" {
            pluginId = attributeDict["id"]
            pluginName = attributeDict["name"]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentValue += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "position" {
            // Format: "12345 ms"
            let numStr = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
            positionMs = Int(numStr)
        } else if elementName == "duration" {
            let numStr = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
            durationMs = Int(numStr)
        }
        currentTag = ""
        currentValue = ""
    }
}

// MARK: - Roku ECP / ECP-2 Client

actor RokuTVClient {
    let host: String
    let port: UInt16

    private let httpSession: URLSession
    private let wsSession: URLSession

    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var isECP2Authenticated = false
    private var connectTask: Task<Void, Error>?
    private var nextRequestId = 1
    private var pendingResponses: [String: CheckedContinuation<[String: String], Error>] = [:]

    /// Roku's official ECP-2 challenge-response key seed.
    private static let ecp2KeySeed = "95E610D0-7C29-44EF-FB0F-97F1FCE4C297"

    init(host: String, port: UInt16 = 8060) {
        self.host = host
        self.port = port

        let httpConfig = URLSessionConfiguration.ephemeral
        httpConfig.timeoutIntervalForRequest = 3.0
        httpConfig.timeoutIntervalForResource = 5.0
        self.httpSession = URLSession(configuration: httpConfig)

        let wsConfig = URLSessionConfiguration.ephemeral
        wsConfig.timeoutIntervalForRequest = 8.0
        wsConfig.timeoutIntervalForResource = 0
        self.wsSession = URLSession(configuration: wsConfig)
    }

    deinit {
        receiveTask?.cancel()
        wsTask?.cancel(with: .goingAway, reason: nil)
        httpSession.invalidateAndCancel()
        wsSession.invalidateAndCancel()
    }

    // MARK: - ECP-2 Auth & Payload Helpers (Internal for Unit Tests)

    static func ecp2TransformKey(_ seed: String = ecp2KeySeed) -> String {
        let hexDigits = Array("0123456789ABCDEF")
        var out = ""
        out.reserveCapacity(seed.count)
        for ch in seed {
            if let val = Int(String(ch), radix: 16) {
                let transformed = (15 - val + 9) & 15
                out.append(hexDigits[transformed])
            } else {
                out.append(ch)
            }
        }
        return out
    }

    static func ecp2AuthResponse(forChallenge challenge: String) -> String {
        let input = challenge + ecp2TransformKey()
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return Data(digest).base64EncodedString()
    }

    static func ecp2CommandJSON(
        request: String,
        requestId: String,
        parameters: [String: String] = [:]
    ) -> String? {
        var dict: [String: String] = [
            "request": request,
            "request-id": requestId,
        ]
        for (k, v) in parameters {
            dict[k] = v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func parseECP2Message(_ text: String) -> [String: String] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (k, v) in obj {
            if let s = v as? String {
                out[k] = s
            } else if let n = v as? NSNumber {
                out[k] = n.stringValue
            }
        }
        return out
    }

    // MARK: - XML Parsing (Internal for Unit Tests)

    static func parseDeviceInfoXML(_ data: Data) -> RokuDeviceInfo? {
        let map = FlatXMLTagParser().parse(data)
        let udn = map["udn"] ?? map["serial-number"] ?? ""
        guard !udn.isEmpty,
              map["vendor-name"]?.localizedCaseInsensitiveContains("Roku") == true
                || map["software-version"] != nil
                || map["model-name"] != nil else {
            return nil
        }
        let name = map["user-device-name"]
            ?? map["friendly-device-name"]
            ?? map["friendly-model-name"]
            ?? map["default-device-name"]
            ?? "Roku"
        let model = map["friendly-model-name"] ?? map["model-name"] ?? "Roku"
        let version = map["software-version"] ?? ""
        let isTV = map["is-tv"]?.lowercased() == "true"
        let ecpMode = map["ecp-setting-mode"]?.lowercased()
        return RokuDeviceInfo(
            id: udn,
            name: name,
            modelName: model,
            softwareVersion: version.isEmpty ? "Roku OS" : "Roku OS \(version)",
            isTV: isTV,
            ecpMode: ecpMode
        )
    }

    static func parseAppsXML(_ data: Data, host: String, port: UInt16 = 8060) -> [TVApp] {
        let raw = RokuAppsXMLParser().parse(data)
        return raw.map { entry in
            TVApp(
                id: entry.id,
                name: entry.name,
                iconURL: "http://\(host):\(port)/query/icon/\(entry.id)"
            )
        }
    }

    static func parseActiveAppXML(_ data: Data) -> (id: String?, name: String?) {
        let parsed = parseActiveAppFullXML(data)
        return (parsed.appId, parsed.appName)
    }

    static func parseActiveAppFullXML(_ data: Data) -> (appId: String?, appName: String?, screensaverId: String?, screensaverName: String?) {
        let raw = RokuAppsXMLParser().parse(data)
        let firstApp = raw.first
        let map = FlatXMLTagParser().parse(data)
        let xml = String(decoding: data, as: UTF8.self)
        var ssId: String? = nil
        var ssName: String? = nil
        if let ssRange = xml.range(of: "<screensaver", options: .caseInsensitive),
           let closeRange = xml.range(of: "</screensaver>", options: .caseInsensitive, range: ssRange.upperBound..<xml.endIndex),
           let gt = xml.range(of: ">", range: ssRange.upperBound..<closeRange.lowerBound) {
            let attrs = String(xml[ssRange.upperBound..<gt.lowerBound])
            if let idMatch = attrs.range(of: #"id="([^"]+)""#, options: .regularExpression) {
                ssId = String(attrs[idMatch]).replacingOccurrences(of: "id=\"", with: "").replacingOccurrences(of: "\"", with: "")
            }
            let text = String(xml[gt.upperBound..<closeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { ssName = text }
        }
        return (firstApp?.id, firstApp?.name ?? map["app"], ssId, ssName)
    }

    static func buildNowPlayingInfo(
        active: (appId: String?, appName: String?, screensaverId: String?, screensaverName: String?),
        media: RokuMediaState?
    ) -> NowPlayingInfo {
        let appName = media?.pluginName ?? active.appName
        let appId = media?.pluginId ?? active.appId
        let isRokuHome = (appName == nil || (appName == "Roku" && appId == nil))
        let isMediaPlayer = (appId == "2213")
            || (appName?.localizedCaseInsensitiveContains("Media Player") == true)

        let rawState = media?.state.lowercased() ?? "none"
        let mappedState: String
        var mediaType = "Video"
        var subtitle: String? = nil

        switch rawState {
        case "play", "ff", "rew":
            mappedState = "Playing"
        case "photo", "slideshow":
            mappedState = "Playing"
            mediaType = "Photo"
            subtitle = "Photo Slideshow"
        case "pause":
            mappedState = "Paused"
        case "buffer", "startup", "open":
            mappedState = "Loading"
        case "stop":
            mappedState = "Stopped"
        default:
            if isRokuHome, let ssName = active.screensaverName {
                return NowPlayingInfo(
                    connected: true,
                    title: ssName,
                    artist: "Screensaver",
                    album: nil,
                    mediaType: "Photo",
                    deviceState: "Playing",
                    position: nil,
                    totalTime: nil,
                    appName: ssName,
                    appId: active.screensaverId,
                    artworkBase64: nil,
                    error: nil
                )
            } else if !isRokuHome, appName != nil {
                mappedState = "Active"
                if isMediaPlayer {
                    mediaType = "Photo"
                    subtitle = "USB / Local Media"
                } else {
                    subtitle = "Open on Roku"
                }
            } else {
                mappedState = "Idle"
            }
        }

        return NowPlayingInfo(
            connected: true,
            title: isRokuHome ? nil : appName,
            artist: subtitle,
            album: nil,
            mediaType: mediaType,
            deviceState: mappedState,
            position: media?.positionSec,
            totalTime: (media?.durationSec ?? 0) > 0 ? media?.durationSec : nil,
            appName: isRokuHome ? nil : appName,
            appId: appId,
            artworkBase64: nil,
            error: nil
        )
    }

    static func parseMediaPlayerXML(_ data: Data) -> RokuMediaState {
        RokuMediaPlayerXMLParser().parse(data)
    }

    static func encodeLiteralKey(_ ch: Character) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let str = String(ch)
        let encoded = str.addingPercentEncoding(withAllowedCharacters: allowed) ?? str
        return "Lit_\(encoded)"
    }

    // MARK: - Probe

    static func probeDeviceInfo(host: String, port: UInt16 = 8060, timeoutSeconds: TimeInterval = 1.5) async -> RokuDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/query/device-info") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }
        do {
            let (data, resp) = try await probeSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return parseDeviceInfoXML(data)
        } catch {
            return nil
        }
    }

    // MARK: - Connection Lifecycle (ECP-2 WebSocket)

    func connect() async throws {
        try await ensureECP2Connected()
    }

    func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        resetWebSocket(error: RokuTVError.notConnected)
    }

    private func ensureECP2Connected() async throws {
        if isECP2Authenticated, wsTask != nil {
            return
        }
        if let existing = connectTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> {
            try await performECP2Handshake()
        }
        connectTask = task
        do {
            try await task.value
            connectTask = nil
        } catch {
            connectTask = nil
            throw error
        }
    }

    private func performECP2Handshake() async throws {
        resetWebSocket(error: RokuTVError.notConnected)

        guard let url = URL(string: "ws://\(host):\(port)/ecp-session") else {
            throw RokuTVError.authenticationFailed("Invalid WebSocket URL")
        }
        var request = URLRequest(url: url)
        request.setValue("ecp-2", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        request.setValue("Android", forHTTPHeaderField: "Origin")
        request.timeoutInterval = 3.5

        let task = wsSession.webSocketTask(with: request)
        self.wsTask = task
        task.resume()

        // Guard handshake with a 3.5s timeout so unresponsive devices fail fast
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled {
                task.cancel(with: .goingAway, reason: nil)
            }
        }
        defer { timeoutTask.cancel() }

        do {
            // 1. Wait for "notify": "authenticate" challenge from Roku
            var challenge: String?
            for _ in 0..<4 {
                let text = try await receiveText(from: task)
                let msg = Self.parseECP2Message(text)
                if msg["notify"] == "authenticate", let c = msg["param-challenge"], !c.isEmpty {
                    challenge = c
                    break
                }
            }
            guard let challenge else {
                throw RokuTVError.authenticationFailed("Missing authentication challenge")
            }

            // 2. Send SHA-1 challenge response
            let responseHash = Self.ecp2AuthResponse(forChallenge: challenge)
            guard let authJSON = Self.ecp2CommandJSON(
                request: "authenticate",
                requestId: "0",
                parameters: [
                    "param-response": responseHash,
                    "param-client-friendly-name": "Dan's TV Remote",
                    "param-has-microphone": "false",
                ]
            ) else {
                throw RokuTVError.authenticationFailed("Failed to serialize auth request")
            }
            try await task.send(.string(authJSON))

            // 3. Await "response": "authenticate" with status 200
            var authOK = false
            var authReason = "Rejected"
            for _ in 0..<4 {
                let text = try await receiveText(from: task)
                let msg = Self.parseECP2Message(text)
                if msg["response"] == "authenticate" || msg["response-id"] == "0" {
                    let status = msg["status"] ?? ""
                    if status == "200" {
                        authOK = true
                    } else {
                        authReason = "\(status) \(msg["status-msg"] ?? "")".trimmingCharacters(in: .whitespaces)
                    }
                    break
                }
            }
            guard authOK else {
                throw RokuTVError.authenticationFailed(authReason)
            }

            self.isECP2Authenticated = true
            self.startReceiveLoop(for: task)
            AppLog.roku.info("Roku ECP-2 WebSocket authenticated on \(self.host, privacy: .public):\(self.port)")
        } catch {
            if self.wsTask === task {
                resetWebSocket(error: error)
            } else {
                task.cancel(with: .goingAway, reason: nil)
            }
            throw error
        }
    }

    private func receiveText(from task: URLSessionWebSocketTask) async throws -> String {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return text
        case .data(let data):
            return String(decoding: data, as: UTF8.self)
        @unknown default:
            return ""
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    let text: String
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(decoding: d, as: UTF8.self)
                    @unknown default: continue
                    }
                    await self?.handleECP2Incoming(text)
                } catch {
                    await self?.handleSocketClosed(task: task, error: error)
                    return
                }
            }
        }
    }

    private func handleECP2Incoming(_ text: String) {
        let msg = Self.parseECP2Message(text)
        if let responseId = msg["response-id"], let cont = pendingResponses.removeValue(forKey: responseId) {
            cont.resume(returning: msg)
        }
    }

    private func handleSocketClosed(task: URLSessionWebSocketTask, error: Error) {
        guard wsTask === task else { return }
        AppLog.roku.info("Roku ECP-2 WebSocket closed on \(self.host, privacy: .public): \(error.localizedDescription, privacy: .public)")
        resetWebSocket(error: error)
    }

    private func resetWebSocket(error: Error) {
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        isECP2Authenticated = false
        let pending = pendingResponses
        pendingResponses.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    @discardableResult
    private func sendECP2Request(_ request: String, parameters: [String: String] = [:]) async throws -> [String: String] {
        try await ensureECP2Connected()
        guard let task = wsTask, isECP2Authenticated else {
            throw RokuTVError.notConnected
        }

        let reqId = String(nextRequestId)
        nextRequestId += 1

        guard let json = Self.ecp2CommandJSON(request: request, requestId: reqId, parameters: parameters) else {
            throw RokuTVError.commandFailed("Invalid command JSON")
        }

        var timeoutTask: Task<Void, Never>?
        defer { timeoutTask?.cancel() }

        let response: [String: String] = try await withCheckedThrowingContinuation { cont in
            pendingResponses[reqId] = cont

            Task { [weak self] in
                do {
                    try await task.send(.string(json))
                } catch {
                    await self?.failPending(requestId: reqId, error: error)
                }
            }

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.failPending(requestId: reqId, error: RokuTVError.commandFailed("Timed out waiting for Roku response"))
            }
        }

        let status = response["status"] ?? "200"
        if !status.hasPrefix("2") {
            let statusMsg = response["status-msg"] ?? "HTTP \(status)"
            throw RokuTVError.commandFailed("\(status) \(statusMsg)")
        }
        return response
    }

    private func failPending(requestId: String, error: Error) {
        if let cont = pendingResponses.removeValue(forKey: requestId) {
            cont.resume(throwing: error)
        }
    }

    /// Sends a command over authenticated ECP-2 WebSocket (works in Roku OS 14.1+ Limited Mode),
    /// retrying once on dropped socket, and falls back to classic HTTP ECP on legacy Roku devices.
    private func sendWithECP2Fallback(
        ecp2Request: String,
        ecp2Parameters: [String: String],
        httpFallbackPath: String
    ) async throws {
        let wasConnected = isECP2Authenticated && wsTask != nil
        do {
            try await sendECP2Request(ecp2Request, parameters: ecp2Parameters)
            return
        } catch {
            if wasConnected {
                // Socket may have gone idle/closed by Roku — reconnect once and retry cleanly
                resetWebSocket(error: error)
                do {
                    try await sendECP2Request(ecp2Request, parameters: ecp2Parameters)
                    return
                } catch {
                    AppLog.roku.warning("Roku ECP-2 retry failed (\(error.localizedDescription, privacy: .public)); falling back to HTTP ECP")
                }
            } else {
                AppLog.roku.warning("Roku ECP-2 unavailable (\(error.localizedDescription, privacy: .public)); falling back to HTTP ECP")
            }
        }

        try await postPath(httpFallbackPath)
    }

    // MARK: - Control

    static func mapCommandToKey(_ command: String) -> String? {
        switch command {
        case "up": return "Up"
        case "down": return "Down"
        case "left": return "Left"
        case "right": return "Right"
        case "select": return "Select"
        case "menu": return "Back"
        case "home": return "Home"
        case "home_hold": return "Info"
        case "play_pause", "play", "pause": return "Play"
        case "skip_backward", "instant_replay": return "InstantReplay"
        case "skip_forward": return "Fwd"
        case "rewind": return "Rev"
        case "search": return "Search"
        case "volume_up": return "VolumeUp"
        case "volume_down": return "VolumeDown"
        case "mute": return "VolumeMute"
        case "turn_off": return "PowerOff"
        case "turn_on": return "PowerOn"
        case "input_source": return "InputTuner"
        case "channel_up": return "ChannelUp"
        case "channel_down": return "ChannelDown"
        case "settings_menu", "info": return "Info"
        case "exit": return "Home"
        case "hdmi1": return "InputHDMI1"
        case "hdmi2": return "InputHDMI2"
        case "hdmi3": return "InputHDMI3"
        case "hdmi4": return "InputHDMI4"
        case "tv_tuner": return "InputTuner"
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await sendWithECP2Fallback(
            ecp2Request: "key-press",
            ecp2Parameters: ["param-key": key],
            httpFallbackPath: "/keypress/\(key)"
        )
    }

    func sendKeyDown(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await sendWithECP2Fallback(
            ecp2Request: "key-down",
            ecp2Parameters: ["param-key": key],
            httpFallbackPath: "/keydown/\(key)"
        )
    }

    func sendKeyUp(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await sendWithECP2Fallback(
            ecp2Request: "key-up",
            ecp2Parameters: ["param-key": key],
            httpFallbackPath: "/keyup/\(key)"
        )
    }

    func sendText(_ text: String) async throws {
        for ch in text {
            let lit = Self.encodeLiteralKey(ch)
            try await sendWithECP2Fallback(
                ecp2Request: "key-press",
                ecp2Parameters: ["param-key": lit],
                httpFallbackPath: "/keypress/\(lit)"
            )
        }
    }

    func sendBackspace() async throws {
        try await sendWithECP2Fallback(
            ecp2Request: "key-press",
            ecp2Parameters: ["param-key": "Backspace"],
            httpFallbackPath: "/keypress/Backspace"
        )
    }

    func fetchApps() async -> [TVApp] {
        guard let data = await fetchQueryData(httpPath: "/query/apps", ecp2Request: "query-apps") else {
            return []
        }
        return Self.parseAppsXML(data, host: host, port: port)
    }

    func launchApp(appId: String) async throws {
        try await sendWithECP2Fallback(
            ecp2Request: "launch",
            ecp2Parameters: ["param-channel-id": appId],
            httpFallbackPath: "/launch/\(appId)"
        )
    }

    func fetchNowPlaying() async -> NowPlayingInfo {
        async let activeDataTask: Data? = fetchQueryData(httpPath: "/query/active-app", ecp2Request: "query-active-app")
        async let playerDataTask: Data? = fetchQueryData(httpPath: "/query/media-player", ecp2Request: "query-media-player")
        let (activeData, playerData) = await (activeDataTask, playerDataTask)

        let active = activeData.map(Self.parseActiveAppFullXML) ?? (nil, nil, nil, nil)
        let media = playerData.map(Self.parseMediaPlayerXML)
        return Self.buildNowPlayingInfo(active: active, media: media)
    }

    /// Queries Roku ECP via HTTP first, falling back to authenticated ECP-2 WebSocket (`content-data` Base64 XML)
    /// when Roku OS 14.1+ Limited Mode blocks HTTP `/query/*` with 403.
    private func fetchQueryData(httpPath: String, ecp2Request: String) async -> Data? {
        if let httpData = await fetchData(path: httpPath) {
            return httpData
        }
        if let resp = try? await sendECP2Request(ecp2Request),
           let b64 = resp["content-data"],
           let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
            return decoded
        }
        return nil
    }

    // MARK: - HTTP Helpers

    private func fetchData(path: String) async -> Data? {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else { return nil }
        do {
            let (data, resp) = try await httpSession.data(from: url)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private func postPath(_ path: String) async throws {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (_, resp) = try await httpSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            AppLog.roku.warning("Roku ECP \(path, privacy: .public) returned HTTP \(http.statusCode)")
            if http.statusCode == 403 {
                throw RokuTVError.limitedMode
            }
            throw RokuTVError.httpError(http.statusCode)
        }
    }
}
