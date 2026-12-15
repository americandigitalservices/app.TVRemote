import Foundation

// MARK: - Roku Models

struct RokuDeviceInfo: Equatable {
    let id: String
    let name: String
    let modelName: String
    let softwareVersion: String
    let isTV: Bool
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

// MARK: - Roku ECP Client

actor RokuTVClient {
    let host: String
    let port: UInt16

    private let session: URLSession

    init(host: String, port: UInt16 = 8060) {
        self.host = host
        self.port = port
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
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
        return RokuDeviceInfo(
            id: udn,
            name: name,
            modelName: model,
            softwareVersion: version.isEmpty ? "Roku OS" : "Roku OS \(version)",
            isTV: isTV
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
        let raw = RokuAppsXMLParser().parse(data)
        if let first = raw.first {
            return (first.id, first.name)
        }
        let map = FlatXMLTagParser().parse(data)
        return (nil, map["app"])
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
        case "skip_backward": return "InstantReplay"
        case "skip_forward": return "Fwd"
        case "rewind": return "Rev"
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
        try await postPath("/keypress/\(key)")
    }

    func sendKeyDown(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await postPath("/keydown/\(key)")
    }

    func sendKeyUp(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await postPath("/keyup/\(key)")
    }

    func sendText(_ text: String) async throws {
        for ch in text {
            let lit = Self.encodeLiteralKey(ch)
            try await postPath("/keypress/\(lit)")
        }
    }

    func sendBackspace() async throws {
        try await postPath("/keypress/Backspace")
    }

    func fetchApps() async -> [TVApp] {
        guard let url = URL(string: "http://\(host):\(port)/query/apps") else { return [] }
        do {
            let (data, resp) = try await session.data(from: url)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return [] }
            return Self.parseAppsXML(data, host: host, port: port)
        } catch {
            AppLog.roku.warning("Failed to fetch Roku apps: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func launchApp(appId: String) async throws {
        try await postPath("/launch/\(appId)")
    }

    func fetchNowPlaying() async -> NowPlayingInfo {
        async let activeDataTask: Data? = fetchData(path: "/query/active-app")
        async let playerDataTask: Data? = fetchData(path: "/query/media-player")
        let (activeData, playerData) = await (activeDataTask, playerDataTask)

        let active: (id: String?, name: String?) = activeData.map(Self.parseActiveAppXML) ?? (id: nil, name: nil)
        let media = playerData.map(Self.parseMediaPlayerXML)

        let mappedState: String = {
            switch media?.state {
            case "play": return "Playing"
            case "pause": return "Paused"
            case "buffer": return "Loading"
            case "stop": return "Stopped"
            default: return "Idle"
            }
        }()

        let appName = media?.pluginName ?? active.name
        let appId = media?.pluginId ?? active.id
        let isRokuHome = (appName == "Roku" && appId == nil)

        return NowPlayingInfo(
            connected: true,
            title: isRokuHome ? nil : appName,
            artist: nil,
            album: nil,
            mediaType: "Video",
            deviceState: mappedState,
            position: media?.positionSec,
            totalTime: (media?.durationSec ?? 0) > 0 ? media?.durationSec : nil,
            appName: isRokuHome ? nil : appName,
            appId: appId,
            artworkBase64: nil,
            error: nil
        )
    }

    // MARK: - HTTP Helpers

    private func fetchData(path: String) async -> Data? {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else { return nil }
        do {
            let (data, resp) = try await session.data(from: url)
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
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            AppLog.roku.warning("Roku ECP \(path, privacy: .public) returned HTTP \(http.statusCode)")
        }
    }
}
