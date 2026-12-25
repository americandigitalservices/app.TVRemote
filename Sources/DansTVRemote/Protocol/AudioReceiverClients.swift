import Foundation
import CommonCrypto

// MARK: - Shared Audio / AVR Device Discovery Info

struct AudioReceiverDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let platform: TVPlatform
    let port: UInt16
    let macAddress: String?
}

enum AudioReceiverError: LocalizedError {
    case invalidURL
    case requestFailed(String)
    case cryptoFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid audio device address"
        case .requestFailed(let msg): return "Audio device error: \(msg)"
        case .cryptoFailed: return "Audio encryption failed"
        }
    }
}

private func tcpSendAndCollect(
    host: String,
    port: UInt16,
    payload: Data,
    label: String,
    connectTimeout: TimeInterval = 1.4,
    readTimeout: TimeInterval = 0.8,
    expectedMinBytes: Int = 5
) async throws -> Data {
    let conn = TCPConnection(host: host, port: port, label: label)
    defer { conn.close() }

    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var continuation: CheckedContinuation<Data, Never>?
        private var finished = false
        private let minBytes: Int

        init(minBytes: Int) { self.minBytes = minBytes }

        func append(_ data: Data) {
            lock.withLock {
                guard !finished else { return }
                buffer.append(data)
                if buffer.count >= minBytes {
                    finished = true
                    let out = buffer
                    let cont = continuation
                    continuation = nil
                    cont?.resume(returning: out)
                }
            }
        }

        func finish() {
            lock.withLock {
                guard !finished else { return }
                finished = true
                let out = buffer
                let cont = continuation
                continuation = nil
                cont?.resume(returning: out)
            }
        }

        func wait(timeoutSeconds: TimeInterval) async -> Data {
            await withCheckedContinuation { cont in
                let immediate: Data? = lock.withLock {
                    if finished || buffer.count >= minBytes {
                        finished = true
                        return buffer
                    }
                    continuation = cont
                    return nil
                }
                if let immediate {
                    cont.resume(returning: immediate)
                    return
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                    self?.finish()
                }
            }
        }
    }

    let collector = Collector(minBytes: expectedMinBytes)
    conn.setHandlers(
        onData: { collector.append($0) },
        onClosed: { _ in collector.finish() }
    )
    try await conn.connect(timeoutSeconds: connectTimeout)
    try await conn.send(payload)
    return await collector.wait(timeoutSeconds: readTimeout)
}

private func extractSimpleXMLTag(_ tag: String, from xml: String) -> String? {
    guard let start = xml.range(of: "<\(tag)>", options: .caseInsensitive),
          let end = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: start.upperBound..<xml.endIndex) else {
        return nil
    }
    let val = String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    return val.isEmpty ? nil : val
}

private func extractXMLAttributeOrTag(_ tag: String, from xml: String) -> String? {
    if let simple = extractSimpleXMLTag(tag, from: xml) {
        return simple
    }
    // Handle <tag attr="...">value</tag>
    guard let openStart = xml.range(of: "<\(tag) ", options: .caseInsensitive),
          let gt = xml.range(of: ">", range: openStart.upperBound..<xml.endIndex),
          let close = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: gt.upperBound..<xml.endIndex) else {
        return nil
    }
    let val = String(xml[gt.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    return val.isEmpty ? nil : val
}

// MARK: - 1. Denon / Marantz AVR & HEOS (TCP :23 + HTTP :8080/:80)

actor DenonMarantzClient {
    let host: String
    let port: UInt16
    private let session: URLSession
    private var localMuted = false
    private var inputCycleIndex = 0
    private static let inputCycle = ["SITV", "SICBL/SAT", "SIBD", "SIGAME", "SIMPLAY", "SIBT"]

    init(host: String, port: UInt16 = 8080) {
        self.host = host
        self.port = port
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    static func probeDeviceInfo(
        host: String,
        ssdpLocations: Set<String> = [],
        timeoutSeconds: TimeInterval = 1.4
    ) async -> AudioReceiverDeviceInfo? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: cfg)
        defer { sess.invalidateAndCancel() }

        for loc in ssdpLocations {
            guard let url = URL(string: loc) else { continue }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let xml = String(decoding: data, as: UTF8.self)
                if let parsed = parseSSDPOrDeviceXML(xml, host: host, port: UInt16(url.port ?? 8080)) {
                    return parsed
                }
            }
        }

        let probeURLs: [(String, UInt16)] = [
            ("http://\(host):8080/goform/Deviceinfo.xml", 8080),
            ("http://\(host)/goform/formMainZone_MainZoneXmlStatusLite.xml", 80),
            ("http://\(host):8080/goform/formMainZone_MainZoneXmlStatusLite.xml", 8080),
        ]
        for (raw, port) in probeURLs {
            guard let url = URL(string: raw) else { continue }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let xml = String(decoding: data, as: UTF8.self)
                if let parsed = parseSSDPOrDeviceXML(xml, host: host, port: port) {
                    return parsed
                }
            }
        }
        return nil
    }

    static func parseSSDPOrDeviceXML(_ xml: String, host: String, port: UInt16 = 8080) -> AudioReceiverDeviceInfo? {
        let isDenonMarantz = xml.localizedCaseInsensitiveContains("Denon")
            || xml.localizedCaseInsensitiveContains("Marantz")
            || xml.localizedCaseInsensitiveContains("HEOS")
            || xml.localizedCaseInsensitiveContains("<Device_Info>")
            || xml.localizedCaseInsensitiveContains("<MasterVolume>")
        guard isDenonMarantz else { return nil }
        let brand = xml.localizedCaseInsensitiveContains("Marantz") ? "Marantz" : "Denon"
        let name = extractSimpleXMLTag("FriendlyName", from: xml)
            ?? extractSimpleXMLTag("ModelName", from: xml)
            ?? "\(brand) AVR"
        let model = extractSimpleXMLTag("ModelName", from: xml) ?? "\(brand) AVR"
        let udn = extractSimpleXMLTag("UDN", from: xml)
            ?? extractSimpleXMLTag("MacAddress", from: xml).map { "denon-\($0)" }
            ?? "denon-\(host)"
        let mac = extractSimpleXMLTag("MacAddress", from: xml)
        return AudioReceiverDeviceInfo(
            id: udn,
            name: name,
            model: model,
            os: "\(brand) AVR / HEOS",
            platform: .denonMarantz,
            port: port,
            macAddress: mac
        )
    }

    static func mapCommandToAVRCode(_ command: String) -> String? {
        switch command {
        case "turn_on": return "PWON"
        case "turn_off": return "PWSTANDBY"
        case "volume_up": return "MVUP"
        case "volume_down": return "MVDOWN"
        case "hdmi_1": return "SICBL/SAT"
        case "hdmi_2": return "SIDVD"
        case "hdmi_3": return "SIBD"
        case "hdmi_4": return "SIGAME"
        case "tv_input": return "SITV"
        case "up": return "MNCUP"
        case "down": return "MNCDN"
        case "left": return "MNCLT"
        case "right": return "MNCRT"
        case "select": return "MNENT"
        case "menu", "exit": return "MNRTN"
        case "home", "settings_menu": return "MNMEN ON"
        case "play", "play_pause": return "NS9A"
        case "pause": return "NS9B"
        case "stop": return "NS9C"
        case "skip_forward", "next": return "NS9D"
        case "skip_backward", "previous": return "NS9E"
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        let avrCmd: String
        if command == "mute" {
            let currentlyMuted = await queryHTTPMuteState() ?? localMuted
            localMuted = !currentlyMuted
            avrCmd = localMuted ? "MUON" : "MUOFF"
        } else if command == "input_source" {
            avrCmd = Self.inputCycle[inputCycleIndex % Self.inputCycle.count]
            inputCycleIndex += 1
        } else {
            guard let mapped = Self.mapCommandToAVRCode(command) else { return }
            avrCmd = mapped
        }

        // Try direct HTTP AppDirect first (doesn't collide with single-slot Telnet :23 sessions),
        // then fall back to raw TCP :23 ASCII command.
        if await sendHTTPAppDirect(avrCmd) {
            return
        }
        try await sendTelnetCommand(avrCmd)
    }

    private func queryHTTPMuteState() async -> Bool? {
        let ports: [UInt16] = port == 80 ? [80, 8080] : [port, 80]
        for p in ports {
            guard let url = URL(string: "http://\(host):\(p)/goform/formMainZone_MainZoneXmlStatusLite.xml") else { continue }
            if let (data, resp) = try? await session.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let xml = String(decoding: data, as: UTF8.self)
                if let muteBlock = extractSimpleXMLTag("Mute", from: xml) {
                    let val = extractSimpleXMLTag("value", from: muteBlock) ?? muteBlock
                    return val.lowercased() == "on"
                }
            }
        }
        return nil
    }

    private func sendHTTPAppDirect(_ cmd: String) async -> Bool {
        let encoded = cmd.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cmd
        let ports: [UInt16] = port == 80 ? [80, 8080] : [port, 80]
        for p in ports {
            guard let url = URL(string: "http://\(host):\(p)/goform/formiPhoneAppDirect.xml?\(encoded)") else { continue }
            if let (_, resp) = try? await session.data(from: url),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return true
            }
        }
        return false
    }

    private func sendTelnetCommand(_ cmd: String) async throws {
        let conn = TCPConnection(host: host, port: 23, label: "denon-telnet")
        defer { conn.close() }
        try await conn.connect(timeoutSeconds: 2.0)
        try await conn.send(Data("\(cmd)\r".utf8))
    }
}

// MARK: - 2. Yamaha MusicCast / YXC (HTTP JSON :80)

actor YamahaMusicCastClient {
    let host: String
    let port: UInt16
    private let session: URLSession
    private var localMuted = false
    private var inputCycleIndex = 0
    private static let inputCycle = ["tv", "hdmi1", "hdmi2", "hdmi3", "optical1", "bluetooth", "airplay"]

    init(host: String, port: UInt16 = 80) {
        self.host = host
        self.port = port
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 80, timeoutSeconds: TimeInterval = 1.4) async -> AudioReceiverDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/YamahaExtendedControl/v1/system/getDeviceInfo") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: cfg)
        defer { sess.invalidateAndCancel() }

        guard let (data, resp) = try? await sess.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return parseDeviceInfoJSON(data, host: host, port: port)
    }

    static func parseDeviceInfoJSON(_ data: Data, host: String, port: UInt16 = 80) -> AudioReceiverDeviceInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["response_code"] as? Int) == 0,
              let model = json["model_name"] as? String, !model.isEmpty else {
            return nil
        }
        let deviceId = (json["device_id"] as? String) ?? "yamaha-\(host)"
        let apiVer = (json["api_version"] as? Double).map { String(format: "%.2f", $0) } ?? "YXC"
        return AudioReceiverDeviceInfo(
            id: "yamaha-\(deviceId)",
            name: "Yamaha \(model)",
            model: model,
            os: "MusicCast \(apiVer)",
            platform: .yamaha,
            port: port,
            macAddress: nil
        )
    }

    static func mapCommandToYXCPath(_ command: String) -> String? {
        switch command {
        case "turn_on": return "/YamahaExtendedControl/v1/main/setPower?power=on"
        case "turn_off": return "/YamahaExtendedControl/v1/main/setPower?power=standby"
        case "volume_up": return "/YamahaExtendedControl/v1/main/setVolume?volume=up&step=3"
        case "volume_down": return "/YamahaExtendedControl/v1/main/setVolume?volume=down&step=3"
        case "hdmi_1": return "/YamahaExtendedControl/v1/main/setInput?input=hdmi1"
        case "hdmi_2": return "/YamahaExtendedControl/v1/main/setInput?input=hdmi2"
        case "hdmi_3": return "/YamahaExtendedControl/v1/main/setInput?input=hdmi3"
        case "hdmi_4": return "/YamahaExtendedControl/v1/main/setInput?input=hdmi4"
        case "tv_input": return "/YamahaExtendedControl/v1/main/setInput?input=tv"
        case "play": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=play"
        case "pause": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=pause"
        case "play_pause": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=play_pause"
        case "stop": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=stop"
        case "skip_forward", "next": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=next"
        case "skip_backward", "previous": return "/YamahaExtendedControl/v1/netusb/setPlayback?playback=previous"
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        let path: String
        if command == "mute" {
            let currentlyMuted = await queryMuteState() ?? localMuted
            localMuted = !currentlyMuted
            path = "/YamahaExtendedControl/v1/main/setMute?enable=\(localMuted ? "true" : "false")"
        } else if command == "input_source" {
            let input = Self.inputCycle[inputCycleIndex % Self.inputCycle.count]
            inputCycleIndex += 1
            path = "/YamahaExtendedControl/v1/main/setInput?input=\(input)"
        } else {
            guard let mapped = Self.mapCommandToYXCPath(command) else { return }
            path = mapped
        }

        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw AudioReceiverError.invalidURL
        }
        let (_, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AudioReceiverError.requestFailed("Yamaha HTTP error")
        }
    }

    private func queryMuteState() async -> Bool? {
        guard let url = URL(string: "http://\(host):\(port)/YamahaExtendedControl/v1/main/getStatus"),
              let (data, resp) = try? await session.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["mute"] as? Bool
    }
}

// MARK: - 3. Sonos Soundbars & Speakers (UPnP / SOAP :1400)

actor SonosClient {
    let host: String
    let port: UInt16
    let rinconId: String?
    private let session: URLSession
    private var localMuted = false
    private var localPlaying = true

    init(host: String, port: UInt16 = 1400, rinconId: String? = nil) {
        self.host = host
        self.port = port
        self.rinconId = rinconId
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 1400, timeoutSeconds: TimeInterval = 1.4) async -> AudioReceiverDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/xml/device_description.xml") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: cfg)
        defer { sess.invalidateAndCancel() }

        guard let (data, resp) = try? await sess.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        let xml = String(decoding: data, as: UTF8.self)
        return parseDeviceDescriptionXML(xml, host: host, port: port)
    }

    static func parseDeviceDescriptionXML(_ xml: String, host: String, port: UInt16 = 1400) -> AudioReceiverDeviceInfo? {
        guard xml.localizedCaseInsensitiveContains("Sonos") else { return nil }
        let room = extractSimpleXMLTag("roomName", from: xml)
        let friendly = extractSimpleXMLTag("friendlyName", from: xml)
        let model = extractSimpleXMLTag("modelName", from: xml) ?? "Sonos"
        let display = room.map { "\($0) (Sonos)" } ?? friendly ?? model
        let udn = extractSimpleXMLTag("UDN", from: xml)?.replacingOccurrences(of: "uuid:", with: "") ?? "sonos-\(host)"
        let sw = extractSimpleXMLTag("softwareVersion", from: xml) ?? "Sonos"
        let mac = extractSimpleXMLTag("MACAddress", from: xml)
        return AudioReceiverDeviceInfo(
            id: udn,
            name: display,
            model: model,
            os: "Sonos \(sw)",
            platform: .sonos,
            port: port,
            macAddress: mac
        )
    }

    static func buildSOAPEnvelope(service: String, action: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:\(action) xmlns:u="\(service)">\(body)</u:\(action)>
          </s:Body>
        </s:Envelope>
        """
    }

    func sendCommand(_ command: String) async throws {
        let rcService = "urn:schemas-upnp-org:service:RenderingControl:1"
        let rcPath = "/MediaRenderer/RenderingControl/Control"
        let avService = "urn:schemas-upnp-org:service:AVTransport:1"
        let avPath = "/MediaRenderer/AVTransport/Control"

        switch command {
        case "volume_up":
            _ = try await postSOAP(path: rcPath, service: rcService, action: "SetRelativeVolume",
                                   body: "<InstanceID>0</InstanceID><Channel>Master</Channel><Adjustment>3</Adjustment>")
        case "volume_down":
            _ = try await postSOAP(path: rcPath, service: rcService, action: "SetRelativeVolume",
                                   body: "<InstanceID>0</InstanceID><Channel>Master</Channel><Adjustment>-3</Adjustment>")
        case "mute":
            let muted = await queryMute() ?? localMuted
            localMuted = !muted
            _ = try await postSOAP(path: rcPath, service: rcService, action: "SetMute",
                                   body: "<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredMute>\(localMuted ? "1" : "0")</DesiredMute>")
        case "play":
            localPlaying = true
            _ = try await postSOAP(path: avPath, service: avService, action: "Play",
                                   body: "<InstanceID>0</InstanceID><Speed>1</Speed>")
        case "pause":
            localPlaying = false
            _ = try await postSOAP(path: avPath, service: avService, action: "Pause",
                                   body: "<InstanceID>0</InstanceID>")
        case "play_pause":
            let state = await queryTransportState()
            let shouldPause = state.map { $0 == "PLAYING" } ?? localPlaying
            localPlaying = !shouldPause
            if shouldPause {
                _ = try await postSOAP(path: avPath, service: avService, action: "Pause",
                                       body: "<InstanceID>0</InstanceID>")
            } else {
                _ = try await postSOAP(path: avPath, service: avService, action: "Play",
                                       body: "<InstanceID>0</InstanceID><Speed>1</Speed>")
            }
        case "stop":
            localPlaying = false
            _ = try await postSOAP(path: avPath, service: avService, action: "Stop",
                                   body: "<InstanceID>0</InstanceID>")
        case "skip_forward", "next":
            _ = try await postSOAP(path: avPath, service: avService, action: "Next",
                                   body: "<InstanceID>0</InstanceID>")
        case "skip_backward", "previous":
            _ = try await postSOAP(path: avPath, service: avService, action: "Previous",
                                   body: "<InstanceID>0</InstanceID>")
        case "tv_input", "hdmi_1", "input_source":
            if let rincon = rinconId, rincon.hasPrefix("RINCON_") {
                let uri = "x-sonos-htastream:\(rincon):spdif"
                _ = try await postSOAP(path: avPath, service: avService, action: "SetAVTransportURI",
                                       body: "<InstanceID>0</InstanceID><CurrentURI>\(uri)</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>")
            }
        default:
            break
        }
    }

    func fetchNowPlaying() async -> NowPlayingInfo? {
        let avService = "urn:schemas-upnp-org:service:AVTransport:1"
        let avPath = "/MediaRenderer/AVTransport/Control"
        let state = await queryTransportState()
        guard let xml = try? await postSOAP(path: avPath, service: avService, action: "GetPositionInfo",
                                            body: "<InstanceID>0</InstanceID>") else {
            return nil
        }
        let uri = extractSimpleXMLTag("TrackURI", from: xml) ?? ""
        let title: String?
        if uri.contains("x-sonos-htastream") {
            title = "TV Audio (HDMI-ARC / Optical)"
        } else {
            let meta = extractSimpleXMLTag("TrackMetaData", from: xml) ?? ""
            let decoded = meta
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
            title = extractSimpleXMLTag("dc:title", from: decoded)
        }
        let deviceState: String?
        switch state {
        case "PLAYING": deviceState = "playing"
        case "PAUSED_PLAYBACK": deviceState = "paused"
        case "STOPPED": deviceState = "idle"
        default: deviceState = nil
        }
        return NowPlayingInfo(
            connected: true,
            title: title,
            artist: nil,
            album: nil,
            mediaType: "audio",
            deviceState: deviceState,
            position: nil,
            totalTime: nil,
            appName: "Sonos",
            appId: nil,
            artworkBase64: nil,
            error: nil
        )
    }

    private func queryMute() async -> Bool? {
        let rcService = "urn:schemas-upnp-org:service:RenderingControl:1"
        guard let xml = try? await postSOAP(path: "/MediaRenderer/RenderingControl/Control",
                                            service: rcService, action: "GetMute",
                                            body: "<InstanceID>0</InstanceID><Channel>Master</Channel>") else {
            return nil
        }
        return extractSimpleXMLTag("CurrentMute", from: xml) == "1"
    }

    private func queryTransportState() async -> String? {
        let avService = "urn:schemas-upnp-org:service:AVTransport:1"
        guard let xml = try? await postSOAP(path: "/MediaRenderer/AVTransport/Control",
                                            service: avService, action: "GetTransportInfo",
                                            body: "<InstanceID>0</InstanceID>") else {
            return nil
        }
        return extractSimpleXMLTag("CurrentTransportState", from: xml)
    }

    private func postSOAP(path: String, service: String, action: String, body: String) async throws -> String {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw AudioReceiverError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(Self.buildSOAPEnvelope(service: service, action: action, body: body).utf8)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AudioReceiverError.requestFailed("Sonos SOAP \(action) failed")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 4. Onkyo / Pioneer / Integra eISCP (TCP :60128)

actor OnkyoPioneerClient {
    let host: String
    let port: UInt16

    init(host: String, port: UInt16 = 60128) {
        self.host = host
        self.port = port
    }

    static func buildEISCPPacket(command: String) -> Data {
        let payload = Data("!1\(command)\r".utf8)
        var packet = Data("ISCP".utf8)
        var headerSize = UInt32(16).bigEndian
        var dataSize = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &headerSize) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &dataSize) { packet.append(contentsOf: $0) }
        packet.append(contentsOf: [0x01, 0x00, 0x00, 0x00])
        packet.append(payload)
        return packet
    }

    static func parseECNResponse(_ raw: String, host: String, defaultPort: UInt16 = 60128) -> AudioReceiverDeviceInfo? {
        guard let range = raw.range(of: "ECN") else { return nil }
        let body = String(raw[range.upperBound...])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
        let parts = body.split(separator: "/").map(String.init)
        guard let model = parts.first, !model.isEmpty else { return nil }
        let port = parts.count > 1 ? (UInt16(parts[1]) ?? defaultPort) : defaultPort
        let mac = parts.count > 3 ? parts[3] : nil
        let brand = model.uppercased().hasPrefix("VSX") || model.uppercased().hasPrefix("SC-") ? "Pioneer" : "Onkyo"
        return AudioReceiverDeviceInfo(
            id: "eiscp-\(mac ?? host)",
            name: "\(brand) \(model)",
            model: model,
            os: "eISCP AVR",
            platform: .onkyoPioneer,
            port: port,
            macAddress: mac
        )
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 60128, timeoutSeconds: TimeInterval = 1.4) async -> AudioReceiverDeviceInfo? {
        do {
            let respData = try await tcpSendAndCollect(
                host: host,
                port: port,
                payload: buildEISCPPacket(command: "ECNQSTN"),
                label: "eiscp-probe",
                connectTimeout: timeoutSeconds,
                readTimeout: 0.7,
                expectedMinBytes: 20
            )
            if !respData.isEmpty {
                let text = String(decoding: respData, as: UTF8.self)
                if let parsed = parseECNResponse(text, host: host, defaultPort: port) {
                    return parsed
                }
            }
            return AudioReceiverDeviceInfo(
                id: "eiscp-\(host)",
                name: "Onkyo / Pioneer AVR (\(host))",
                model: "eISCP Receiver",
                os: "eISCP AVR",
                platform: .onkyoPioneer,
                port: port,
                macAddress: nil
            )
        } catch {
            return nil
        }
    }

    static func mapCommandToEISCP(_ command: String) -> String? {
        switch command {
        case "turn_on": return "PWR01"
        case "turn_off": return "PWR00"
        case "volume_up": return "MVLUP"
        case "volume_down": return "MVLDOWN"
        case "mute": return "AMTTG"
        case "hdmi_1": return "SLI10"
        case "hdmi_2": return "SLI01"
        case "hdmi_3": return "SLI02"
        case "hdmi_4": return "SLI03"
        case "tv_input": return "SLI12"
        case "input_source": return "SLIUP"
        case "up": return "OSDUP"
        case "down": return "OSDDOWN"
        case "left": return "OSDLEFT"
        case "right": return "OSDRIGHT"
        case "select": return "OSDENTER"
        case "menu", "exit": return "OSDEXIT"
        case "home", "settings_menu": return "OSDMENU"
        case "play", "play_pause": return "NTCPLAY"
        case "pause": return "NTCPAUSE"
        case "stop": return "NTCSTOP"
        case "skip_forward", "next": return "NTCTRUP"
        case "skip_backward", "previous": return "NTCTRDN"
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        guard let code = Self.mapCommandToEISCP(command) else { return }
        let conn = TCPConnection(host: host, port: port, label: "eiscp")
        defer { conn.close() }
        try await conn.connect(timeoutSeconds: 2.0)
        try await conn.send(Self.buildEISCPPacket(command: code))
    }
}

// MARK: - 5. Samsung Wi-Fi Soundbar (WAM HTTP XML :55001 / :56001)

actor SamsungSoundbarClient {
    let host: String
    let port: UInt16
    private let session: URLSession
    private var localVolume = 15
    private var localMuted = false
    private var inputCycleIndex = 0
    private static let inputCycle = ["optical", "hdmi1", "hdmi2", "bt", "wifi"]

    init(host: String, port: UInt16 = 55001) {
        self.host = host
        self.port = port
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 6.0
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Percent-encodes `<`, `>`, `"`, and spaces without over-encoding `/` or `=` (which drops Samsung WAM connections).
    static func encodeUICCommand(_ rawXML: String) -> String {
        rawXML
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: "\"", with: "%22")
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 55001, timeoutSeconds: TimeInterval = 1.4) async -> AudioReceiverDeviceInfo? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: cfg)
        defer { sess.invalidateAndCancel() }

        let ports: [UInt16] = port == 56001 ? [56001, 55001] : [port, 56001]
        for p in ports {
            let cmd = encodeUICCommand("<name>GetSpkName</name>")
            guard let url = URL(string: "http://\(host):\(p)/UIC?cmd=\(cmd)") else { continue }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let xml = String(decoding: data, as: UTF8.self)
                if let parsed = parseSpkNameXML(xml, host: host, port: p) {
                    return parsed
                }
            }
        }
        return nil
    }

    static func parseSpkNameXML(_ xml: String, host: String, port: UInt16 = 55001) -> AudioReceiverDeviceInfo? {
        guard xml.localizedCaseInsensitiveContains("<UIC>") || xml.localizedCaseInsensitiveContains("spkname") else {
            return nil
        }
        let rawName = extractSimpleXMLTag("spkname", from: xml) ?? "Samsung Soundbar"
        let cleanName = rawName.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
        return AudioReceiverDeviceInfo(
            id: "samsung-sb-\(host)",
            name: cleanName.isEmpty ? "Samsung Soundbar" : cleanName,
            model: "Samsung Wi-Fi Soundbar",
            os: "Samsung WAM",
            platform: .samsungSoundbar,
            port: port,
            macAddress: nil
        )
    }

    func sendCommand(_ command: String) async throws {
        switch command {
        case "volume_up":
            let cur = await queryVolume() ?? localVolume
            localVolume = min(100, cur + 2)
            _ = try await sendUIC("<name>SetVolume</name><p type=\"dec\" name=\"volume\" val=\"\(localVolume)\"/>")
        case "volume_down":
            let cur = await queryVolume() ?? localVolume
            localVolume = max(0, cur - 2)
            _ = try await sendUIC("<name>SetVolume</name><p type=\"dec\" name=\"volume\" val=\"\(localVolume)\"/>")
        case "mute":
            let muted = await queryMute() ?? localMuted
            localMuted = !muted
            _ = try await sendUIC("<name>SetMute</name><p type=\"str\" name=\"mute\" val=\"\(localMuted ? "on" : "off")\"/>")
        case "play", "play_pause":
            _ = try await sendUIC("<name>SetPlaybackControl</name><p type=\"str\" name=\"playbackcontrol\" val=\"play\"/>")
        case "pause":
            _ = try await sendUIC("<name>SetPlaybackControl</name><p type=\"str\" name=\"playbackcontrol\" val=\"pause\"/>")
        case "hdmi_1":
            _ = try await sendUIC("<name>SetFunc</name><p type=\"str\" name=\"function\" val=\"hdmi1\"/>")
        case "hdmi_2":
            _ = try await sendUIC("<name>SetFunc</name><p type=\"str\" name=\"function\" val=\"hdmi2\"/>")
        case "tv_input":
            _ = try await sendUIC("<name>SetFunc</name><p type=\"str\" name=\"function\" val=\"optical\"/>")
        case "input_source":
            let fn = Self.inputCycle[inputCycleIndex % Self.inputCycle.count]
            inputCycleIndex += 1
            _ = try await sendUIC("<name>SetFunc</name><p type=\"str\" name=\"function\" val=\"\(fn)\"/>")
        default:
            break
        }
    }

    private func queryVolume() async -> Int? {
        guard let xml = try? await sendUIC("<name>GetVolume</name>"),
              let str = extractSimpleXMLTag("volume", from: xml) else { return nil }
        return Int(str)
    }

    private func queryMute() async -> Bool? {
        guard let xml = try? await sendUIC("<name>GetMute</name>"),
              let str = extractSimpleXMLTag("mute", from: xml) else { return nil }
        return str.lowercased() == "on" || str == "1"
    }

    private func sendUIC(_ rawCmd: String) async throws -> String {
        let encoded = Self.encodeUICCommand(rawCmd)
        guard let url = URL(string: "http://\(host):\(port)/UIC?cmd=\(encoded)") else {
            throw AudioReceiverError.invalidURL
        }
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AudioReceiverError.requestFailed("Samsung Soundbar HTTP error")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 6. LG Wi-Fi Soundbar (Temescal AES-256-CBC TCP :9741)

actor LGSoundbarClient {
    let host: String
    let port: UInt16
    private var localVolume = 15
    private var localMuted = false
    private var funcIndex = 0
    // LG Speaker function IDs: 0=Wi-Fi, 1=Bluetooth, 2=Portable, 3=Aux, 4=Optical, 6=HDMI, 13=HDMI2, 19=HDMI-ARC
    private static let funcCycle = [19, 4, 6, 13, 1, 0]

    private static let aesKey = Data("T^&*J%^7tr~4^%^&I(o%^!jIJ__+a0 k".utf8) // 32 bytes
    private static let aesIV  = Data("'%^Ur7gy$~t+f)%@".utf8)                // 16 bytes

    init(host: String, port: UInt16 = 9741) {
        self.host = host
        self.port = port
    }

    static func encryptPacket(_ jsonString: String) throws -> Data {
        let plaintext = Data(jsonString.utf8)
        let outCapacity = plaintext.count + kCCBlockSizeAES128
        var outBytes = Data(count: outCapacity)
        var outLength = 0

        let status = outBytes.withUnsafeMutableBytes { outPtr in
            plaintext.withUnsafeBytes { inPtr in
                aesKey.withUnsafeBytes { keyPtr in
                    aesIV.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, aesKey.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, plaintext.count,
                            outPtr.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw AudioReceiverError.cryptoFailed }
        let cipher = outBytes.prefix(outLength)
        var frame = Data([0x10])
        var lenBE = UInt32(cipher.count).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        frame.append(cipher)
        return frame
    }

    static func decryptPayload(_ cipher: Data) -> String? {
        guard !cipher.isEmpty, cipher.count % kCCBlockSizeAES128 == 0 else { return nil }
        let outCapacity = cipher.count + kCCBlockSizeAES128
        var outBytes = Data(count: outCapacity)
        var outLength = 0

        let status = outBytes.withUnsafeMutableBytes { outPtr in
            cipher.withUnsafeBytes { inPtr in
                aesKey.withUnsafeBytes { keyPtr in
                    aesIV.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, aesKey.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, cipher.count,
                            outPtr.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return String(decoding: outBytes.prefix(outLength), as: UTF8.self)
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 9741, timeoutSeconds: TimeInterval = 1.4) async -> AudioReceiverDeviceInfo? {
        do {
            let packet = try encryptPacket(#"{"cmd":"get","msg":"SPK_LIST_VIEW_INFO"}"#)
            let resp = try await tcpSendAndCollect(
                host: host,
                port: port,
                payload: packet,
                label: "lg-sb-probe",
                connectTimeout: timeoutSeconds,
                readTimeout: 0.9,
                expectedMinBytes: 21
            )
            if resp.count >= 5, resp.first == 0x10 {
                let len = Int(UInt32(resp[1]) << 24 | UInt32(resp[2]) << 16 | UInt32(resp[3]) << 8 | UInt32(resp[4]))
                if len > 0, resp.count >= 5 + len {
                    let cipher = resp.subdata(in: 5..<(5 + len))
                    if let jsonText = decryptPayload(cipher),
                       let obj = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any],
                       let data = obj["data"] as? [String: Any] {
                        let name = (data["s_user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "LG Soundbar"
                        let mac = data["s_mac"] as? String
                        return AudioReceiverDeviceInfo(
                            id: "lg-sb-\(mac ?? host)",
                            name: name,
                            model: "LG Wi-Fi Soundbar",
                            os: "LG Soundbar",
                            platform: .lgSoundbar,
                            port: port,
                            macAddress: mac
                        )
                    }
                }
            }
            return AudioReceiverDeviceInfo(
                id: "lg-sb-\(host)",
                name: "LG Soundbar (\(host))",
                model: "LG Wi-Fi Soundbar",
                os: "LG Soundbar",
                platform: .lgSoundbar,
                port: port,
                macAddress: nil
            )
        } catch {
            return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        let payload: String
        switch command {
        case "volume_up":
            let cur = await querySpeakerState()?.vol ?? localVolume
            localVolume = min(100, cur + 2)
            payload = #"{"cmd":"set","data":{"i_vol":\#(localVolume)},"msg":"SPK_LIST_VIEW_INFO"}"#
        case "volume_down":
            let cur = await querySpeakerState()?.vol ?? localVolume
            localVolume = max(0, cur - 2)
            payload = #"{"cmd":"set","data":{"i_vol":\#(localVolume)},"msg":"SPK_LIST_VIEW_INFO"}"#
        case "mute":
            let cur = await querySpeakerState()?.muted ?? localMuted
            localMuted = !cur
            payload = #"{"cmd":"set","data":{"b_mute":\#(localMuted ? "true" : "false")},"msg":"SPK_LIST_VIEW_INFO"}"#
        case "turn_on":
            payload = #"{"cmd":"set","data":{"b_powerstatus":true},"msg":"SPK_LIST_VIEW_INFO"}"#
        case "turn_off":
            payload = #"{"cmd":"set","data":{"b_powerstatus":false},"msg":"SPK_LIST_VIEW_INFO"}"#
        case "tv_input":
            payload = #"{"cmd":"set","data":{"i_curr_func":19},"msg":"FUNC_VIEW_INFO"}"#
        case "hdmi_1":
            payload = #"{"cmd":"set","data":{"i_curr_func":6},"msg":"FUNC_VIEW_INFO"}"#
        case "hdmi_2":
            payload = #"{"cmd":"set","data":{"i_curr_func":13},"msg":"FUNC_VIEW_INFO"}"#
        case "input_source":
            let fn = Self.funcCycle[funcIndex % Self.funcCycle.count]
            funcIndex += 1
            payload = #"{"cmd":"set","data":{"i_curr_func":\#(fn)},"msg":"FUNC_VIEW_INFO"}"#
        default:
            return
        }

        let conn = TCPConnection(host: host, port: port, label: "lg-sb")
        defer { conn.close() }
        try await conn.connect(timeoutSeconds: 2.0)
        try await conn.send(try Self.encryptPacket(payload))
    }

    private func querySpeakerState() async -> (vol: Int, muted: Bool)? {
        do {
            let packet = try Self.encryptPacket(#"{"cmd":"get","msg":"SPK_LIST_VIEW_INFO"}"#)
            let resp = try await tcpSendAndCollect(
                host: host,
                port: port,
                payload: packet,
                label: "lg-sb-q",
                connectTimeout: 1.5,
                readTimeout: 0.9,
                expectedMinBytes: 21
            )
            guard resp.count >= 5, resp.first == 0x10 else { return nil }
            let len = Int(UInt32(resp[1]) << 24 | UInt32(resp[2]) << 16 | UInt32(resp[3]) << 8 | UInt32(resp[4]))
            guard len > 0, resp.count >= 5 + len else { return nil }
            let cipher = resp.subdata(in: 5..<(5 + len))
            guard let jsonText = Self.decryptPayload(cipher),
                  let obj = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any],
                  let data = obj["data"] as? [String: Any] else { return nil }
            let vol = (data["i_vol"] as? Int) ?? localVolume
            let muted = (data["b_mute"] as? Bool) ?? localMuted
            return (vol, muted)
        } catch {
            return nil
        }
    }
}

// MARK: - Unified Audio / AVR Dispatcher (used for both Standalone & Linked Audio Device routing)

enum AudioDeviceDispatcher {
    static func sendCommand(_ command: String, to device: TVDevice) async throws {
        switch device.platform {
        case .denonMarantz:
            let client = DenonMarantzClient(host: device.address, port: device.servicePort == 0 ? 8080 : device.servicePort)
            try await client.sendCommand(command)
        case .yamaha:
            let client = YamahaMusicCastClient(host: device.address, port: device.servicePort == 0 ? 80 : device.servicePort)
            try await client.sendCommand(command)
        case .sonos:
            let client = SonosClient(host: device.address, port: device.servicePort == 0 ? 1400 : device.servicePort, rinconId: device.id)
            try await client.sendCommand(command)
        case .onkyoPioneer:
            let client = OnkyoPioneerClient(host: device.address, port: device.servicePort == 0 ? 60128 : device.servicePort)
            try await client.sendCommand(command)
        case .samsungSoundbar:
            let client = SamsungSoundbarClient(host: device.address, port: device.servicePort == 0 ? 55001 : device.servicePort)
            try await client.sendCommand(command)
        case .lgSoundbar:
            let client = LGSoundbarClient(host: device.address, port: device.servicePort == 0 ? 9741 : device.servicePort)
            try await client.sendCommand(command)
        default:
            break
        }
    }
}
