import Foundation

// MARK: - LG NetCast Errors & Models (2012–2014 Pre-webOS, HTTP :8080 ROAP/UDAP)

enum LGNetCastError: LocalizedError {
    case invalidURL
    case notPaired
    case pairingFailed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid LG NetCast address"
        case .notPaired: return "LG NetCast TV is not paired"
        case .pairingFailed(let msg): return "LG NetCast pairing failed: \(msg)"
        case .requestFailed(let msg): return "LG NetCast error: \(msg)"
        }
    }
}

/// Pure-Swift client for legacy LG NetCast 3.0 / 4.0 Smart TVs (2012–2014) using ROAP/UDAP XML over HTTP `:8080`.
actor LGNetCastClient {
    let host: String
    let port: UInt16

    private let session: URLSession
    private var pairingKey: String?
    private var sessionId: String?
    private var useUDAP: Bool = false

    init(host: String, port: UInt16 = 8080) {
        self.host = host
        self.port = port
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Discovery Probe & Parsers (Testable)

    static func parseSSDPDescriptionXML(_ xml: String, host: String) -> LGDeviceInfo? {
        let isLG = xml.localizedCaseInsensitiveContains("LG Electronics")
            || xml.localizedCaseInsensitiveContains("LGE")
            || xml.localizedCaseInsensitiveContains("NetCast")
            || xml.localizedCaseInsensitiveContains("UDAP")
        guard isLG, !xml.localizedCaseInsensitiveContains("webOS") else { return nil }
        let name = extractXMLTag("friendlyName", from: xml) ?? "LG NetCast TV"
        let model = extractXMLTag("modelName", from: xml) ?? "LG NetCast TV"
        let udn = extractXMLTag("UDN", from: xml) ?? "lg-netcast-\(host)"
        return LGDeviceInfo(
            id: udn,
            name: name,
            modelName: model,
            os: "NetCast",
            port: 8080,
            macAddress: nil
        )
    }

    /// Probes plain HTTP `:8080` for LG NetCast ROAP/UDAP endpoints (never matches HTTPS Fire TV).
    static func probeHTTP(host: String, port: UInt16 = 8080, timeoutSeconds: TimeInterval = 1.2) async -> LGDeviceInfo? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        for path in ["/roap/api/data?target=context_ui", "/udap/api/data?target=context_ui"] {
            guard let url = URL(string: "http://\(host):\(port)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.setValue("UDAP/2.0", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await probeSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (http.statusCode == 200 || http.statusCode == 401 || http.statusCode == 403) {
                let text = String(decoding: data, as: UTF8.self)
                let server = http.value(forHTTPHeaderField: "Server") ?? ""
                if text.localizedCaseInsensitiveContains("roap")
                    || text.localizedCaseInsensitiveContains("udap")
                    || text.localizedCaseInsensitiveContains("envelope")
                    || server.localizedCaseInsensitiveContains("UDAP")
                    || server.localizedCaseInsensitiveContains("LG") {
                    return LGDeviceInfo(
                        id: "lg-netcast-\(host)",
                        name: "LG NetCast TV (\(host))",
                        modelName: "LG NetCast TV",
                        os: "NetCast",
                        port: port,
                        macAddress: nil
                    )
                }
            }
        }
        return nil
    }

    static func buildAuthKeyRequestXML(udap: Bool = false) -> String {
        if udap {
            return "<?xml version=\"1.0\" encoding=\"utf-8\"?><envelope><api type=\"pairing\"><name>showKey</name></api></envelope>"
        }
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><auth><type>AuthKeyReq</type></auth>"
    }

    static func buildAuthSessionRequestXML(pin: String, udap: Bool = false) -> String {
        let escaped = xmlEscape(pin)
        if udap {
            return "<?xml version=\"1.0\" encoding=\"utf-8\"?><envelope><api type=\"pairing\"><name>hello</name><value>\(escaped)</value><port>8080</port></api></envelope>"
        }
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><auth><type>AuthReq</type><value>\(escaped)</value></auth>"
    }

    static func buildKeyCommandXML(code: Int, sessionId: String? = nil, udap: Bool = false) -> String {
        if udap {
            return "<?xml version=\"1.0\" encoding=\"utf-8\"?><envelope><api type=\"command\"><name>HandleKeyInput</name><value>\(code)</value></api></envelope>"
        }
        let sessionTag = sessionId.map { "<session>\(xmlEscape($0))</session>" } ?? ""
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><command>\(sessionTag)<name>HandleKeyInput</name><value>\(code)</value></command>"
    }

    static func parseSessionID(from xml: String) -> String? {
        extractXMLTag("session", from: xml)
    }

    static func mapCommandToKeyCode(_ command: String) -> Int? {
        switch command {
        case "turn_off", "turn_on": return 1
        case "num_0": return 2
        case "num_1": return 3
        case "num_2": return 4
        case "num_3": return 5
        case "num_4": return 6
        case "num_5": return 7
        case "num_6": return 8
        case "num_7": return 9
        case "num_8": return 10
        case "num_9": return 11
        case "up": return 12
        case "down": return 13
        case "left": return 14
        case "right": return 15
        case "select": return 20
        case "home": return 21
        case "menu": return 23
        case "volume_up": return 24
        case "volume_down": return 25
        case "mute": return 26
        case "channel_up": return 27
        case "channel_down": return 28
        case "color_blue": return 29
        case "color_green": return 30
        case "color_red": return 31
        case "color_yellow": return 32
        case "play", "play_pause": return 33
        case "pause": return 34
        case "stop": return 35
        case "skip_forward": return 36
        case "skip_backward": return 37
        case "captions": return 39
        case "guide": return 44
        case "info": return 45
        case "input_source": return 47
        case "num_dash": return 402
        case "channel_prev": return 403
        case "settings_menu", "home_hold": return 405
        case "exit": return 412
        default: return nil
        }
    }

    // MARK: - Pairing & Session Management

    /// Requests the LG NetCast TV to display its 6-digit pairing key on screen.
    func startPairing() async throws {
        // Try ROAP first (NetCast 4.0 / 2013+), then UDAP 2.0 (NetCast 3.0 / 2012)
        if let ok = try? await postXML(path: "/roap/api/auth", xml: Self.buildAuthKeyRequestXML(udap: false)), ok {
            useUDAP = false
            return
        }
        if let ok = try? await postXML(path: "/udap/api/pairing", xml: Self.buildAuthKeyRequestXML(udap: true)), ok {
            useUDAP = true
            return
        }
        throw LGNetCastError.pairingFailed("TV did not respond to NetCast pairing request")
    }

    /// Authenticates with the 6-digit PIN displayed on screen and returns the pairing key for persistence.
    func finishPairing(pin: String) async throws -> String {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LGNetCastError.pairingFailed("Pairing key cannot be empty")
        }
        try await establishSession(pairingKey: trimmed)
        return trimmed
    }

    func connect(pairingKey: String) async throws {
        try await establishSession(pairingKey: pairingKey)
    }

    private func establishSession(pairingKey: String) async throws {
        let roapPath = "/roap/api/auth"
        let udapPath = "/udap/api/pairing"
        let attempts: [(path: String, udap: Bool)] = useUDAP
            ? [(udapPath, true), (roapPath, false)]
            : [(roapPath, false), (udapPath, true)]

        for attempt in attempts {
            let xml = Self.buildAuthSessionRequestXML(pin: pairingKey, udap: attempt.udap)
            guard let url = URL(string: "http://\(host):\(port)\(attempt.path)") else {
                throw LGNetCastError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue(attempt.udap ? "text/xml; charset=utf-8" : "application/atom+xml", forHTTPHeaderField: "Content-Type")
            req.setValue("UDAP/2.0", forHTTPHeaderField: "User-Agent")
            req.httpBody = Data(xml.utf8)

            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                let text = String(decoding: data, as: UTF8.self)
                self.useUDAP = attempt.udap
                self.pairingKey = pairingKey
                self.sessionId = Self.parseSessionID(from: text)
                AppLog.lg.info("Connected to LG NetCast TV at \(self.host):\(self.port) (udap=\(attempt.udap))")
                return
            }
        }
        throw LGNetCastError.pairingFailed("Invalid pairing key or TV rejected session")
    }

    func sendCommand(_ command: String) async throws {
        guard let code = Self.mapCommandToKeyCode(command) else { return }
        if pairingKey == nil {
            throw LGNetCastError.notPaired
        }
        let path = useUDAP ? "/udap/api/command" : "/roap/api/command"
        let xml = Self.buildKeyCommandXML(code: code, sessionId: sessionId, udap: useUDAP)
        let ok = try await postXML(path: path, xml: xml)
        if !ok, let key = pairingKey {
            // Re-establish session once on 401/expired session
            try await establishSession(pairingKey: key)
            let retryXML = Self.buildKeyCommandXML(code: code, sessionId: sessionId, udap: useUDAP)
            _ = try await postXML(path: path, xml: retryXML)
        }
    }

    func disconnect() {
        sessionId = nil
    }

    private func postXML(path: String, xml: String) async throws -> Bool {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw LGNetCastError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(useUDAP ? "text/xml; charset=utf-8" : "application/atom+xml", forHTTPHeaderField: "Content-Type")
        req.setValue("UDAP/2.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(xml.utf8)
        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { return false }
        return (200...299).contains(http.statusCode)
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>", options: .caseInsensitive),
              let endRange = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    private static func xmlEscape(_ str: String) -> String {
        str
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
