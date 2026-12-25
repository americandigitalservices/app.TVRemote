import Foundation

// MARK: - Sony Bravia Models & Errors

enum SonyBraviaError: LocalizedError {
    case invalidURL
    case notPaired
    case pairingFailed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Sony Bravia address"
        case .notPaired: return "Sony Bravia is not paired"
        case .pairingFailed(let msg): return "Sony Bravia pairing failed: \(msg)"
        case .requestFailed(let msg): return "Sony Bravia error: \(msg)"
        }
    }
}

struct SonyDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let macAddress: String?
}

// MARK: - Sony Bravia JSON-RPC + IRCC-IP Client

actor SonyBraviaClient {
    let host: String
    let port: UInt16

    private let session: URLSession
    private var authCookie: String?
    private var psk: String?

    init(host: String, port: UInt16 = 80) {
        self.host = host
        self.port = port
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Probe & Parsers (Testable)

    static func parseSystemInfoJSON(_ data: Data, host: String) -> SonyDeviceInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [[String: Any]],
              let info = result.first else {
            return nil
        }
        let product = (info["product"] as? String) ?? ""
        let model = (info["model"] as? String) ?? ""
        guard product.localizedCaseInsensitiveContains("TV")
                || model.uppercased().hasPrefix("KD-")
                || model.uppercased().hasPrefix("XR-")
                || model.uppercased().hasPrefix("KDL-")
                || model.uppercased().hasPrefix("XBR-")
                || info["macAddr"] != nil else {
            return nil
        }
        let name = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Sony Bravia"
        let displayModel = model.isEmpty ? "Sony Bravia TV" : model
        let serial = (info["serial"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "sony-\(host)"
        let mac = (info["macAddr"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SonyDeviceInfo(id: serial, name: name, model: displayModel, macAddress: mac)
    }

    static func parseApplicationListJSON(_ data: Data) -> [TVApp] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [[[String: Any]]],
              let list = result.first else {
            return []
        }
        var apps: [TVApp] = []
        var seen = Set<String>()
        for entry in list {
            guard let uri = entry["uri"] as? String, !uri.isEmpty,
                  let title = entry["title"] as? String, !title.isEmpty,
                  !seen.contains(uri) else {
                continue
            }
            seen.insert(uri)
            let icon = entry["icon"] as? String
            apps.append(TVApp(id: uri, name: title, iconURL: icon))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func buildIRCCSOAPEnvelope(code: String) -> String {
        """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:X_SendIRCC xmlns:u="urn:schemas-sony-com:service:IRCC:1">
              <IRCCCode>\(code)</IRCCCode>
            </u:X_SendIRCC>
          </s:Body>
        </s:Envelope>
        """
    }

    static func probeDeviceInfo(host: String, port: UInt16 = 80, timeoutSeconds: TimeInterval = 1.2) async -> SonyDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/sony/system") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"method\":\"getSystemInformation\",\"id\":1,\"params\":[],\"version\":\"1.0\"}".utf8)
        do {
            let (data, resp) = try await probeSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return parseSystemInfoJSON(data, host: host)
        } catch {
            return nil
        }
    }

    // MARK: - Auth (4-Digit PIN Cookie or Pre-Shared Key)

    func configureAuth(cookie: String?, psk: String?) {
        self.authCookie = cookie
        self.psk = psk
    }

    /// Triggers the 4-digit PIN popup on the Sony Bravia TV via `/sony/accessControl`.
    func startPairing() async throws {
        guard let url = URL(string: "http://\(host):\(port)/sony/accessControl") else {
            throw SonyBraviaError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.actRegisterBody()
        // Sony responds 401 Unauthorized when displaying the PIN on the TV screen — that's expected!
        _ = try await session.data(for: req)
    }

    /// Completes Sony Bravia pairing with the 4-digit PIN (returns auth cookie) or accepts a PSK.
    func finishPairing(pin: String) async throws -> (cookie: String?, psk: String?) {
        guard let url = URL(string: "http://\(host):\(port)/sony/accessControl") else {
            throw SonyBraviaError.invalidURL
        }
        let cleaned = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let basic = Data(":\(cleaned)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.httpBody = Self.actRegisterBody()

        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            if let setCookie = http.value(forHTTPHeaderField: "Set-Cookie"),
               let firstPart = setCookie.split(separator: ";").first {
                let cookie = String(firstPart)
                self.authCookie = cookie
                return (cookie, nil)
            }
            return ("authorized", nil)
        }

        // Fallback: if user entered a Pre-Shared Key (PSK), verify it via getPowerStatus
        if let sysURL = URL(string: "http://\(host):\(port)/sony/system") {
            var pskReq = URLRequest(url: sysURL)
            pskReq.httpMethod = "POST"
            pskReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            pskReq.setValue(cleaned, forHTTPHeaderField: "X-Auth-PSK")
            pskReq.httpBody = Data("{\"method\":\"getPowerStatus\",\"id\":2,\"params\":[],\"version\":\"1.0\"}".utf8)
            if let (_, pskResp) = try? await session.data(for: pskReq),
               let http = pskResp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                self.psk = cleaned
                return (nil, cleaned)
            }
        }

        throw SonyBraviaError.pairingFailed("PIN or Pre-Shared Key rejected by Sony Bravia")
    }

    private static func actRegisterBody() -> Data {
        let clientId = "DansTVRemote:\(DeviceIdentity.localMAC)"
        let obj: [String: Any] = [
            "method": "actRegister",
            "id": 8,
            "params": [
                [
                    "clientid": clientId,
                    "nickname": "Dan's TV Remote",
                    "level": "private",
                ],
                [
                    ["value": "yes", "function": "WOL"],
                ],
            ],
            "version": "1.0",
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    // MARK: - Commands (IRCC-IP & System Power)

    static let irccCodes: [String: String] = [
        "up": "AAAAAQAAAAEAAAB0Aw==",
        "down": "AAAAAQAAAAEAAAB1Aw==",
        "left": "AAAAAQAAAAEAAAA0Aw==",
        "right": "AAAAAQAAAAEAAAAzAw==",
        "select": "AAAAAQAAAAEAAABlAw==",
        "menu": "AAAAAgAAAJcAAAAjAw==",
        "home": "AAAAAQAAAAEAAABgAw==",
        "home_hold": "AAAAAgAAAJcAAAA2Aw==",
        "play_pause": "AAAAAgAAAJcAAAAaAw==",
        "play": "AAAAAgAAAJcAAAAaAw==",
        "pause": "AAAAAgAAAJcAAAAZAw==",
        "skip_backward": "AAAAAgAAAJcAAAAbAw==",
        "skip_forward": "AAAAAgAAAJcAAAAcAw==",
        "volume_up": "AAAAAQAAAAEAAAASAw==",
        "volume_down": "AAAAAQAAAAEAAAATAw==",
        "mute": "AAAAAQAAAAEAAAAUAw==",
        "turn_off": "AAAAAQAAAAEAAAAvAw==",
        "turn_on": "AAAAAQAAAAEAAAAuAw==",
        "input_source": "AAAAAQAAAAEAAAAlAw==",
        "channel_up": "AAAAAQAAAAEAAAAQAw==",
        "channel_down": "AAAAAQAAAAEAAAARAw==",
        "channel_prev": "AAAAAQAAAAEAAAA7Aw==",
        "guide": "AAAAAQAAAAEAAAAOAw==",
        "settings_menu": "AAAAAgAAAJcAAAA2Aw==",
        "info": "AAAAAQAAAAEAAAA6Aw==",
        "exit": "AAAAAQAAAAEAAABjAw==",
        "stop": "AAAAAgAAAJcAAAAYAw==",
        "captions": "AAAAAgAAAJcAAAAoAw==",
        "hdmi1": "AAAAAgAAABoAAABaAw==",
        "hdmi2": "AAAAAgAAABoAAABbAw==",
        "hdmi3": "AAAAAgAAABoAAABcAw==",
        "hdmi4": "AAAAAgAAABoAAABdAw==",
        "tv_tuner": "AAAAAQAAAAEAAAAkAw==",
        "color_red": "AAAAAgAAAJcAAAAlAw==",
        "color_green": "AAAAAgAAAJcAAAAmAw==",
        "color_yellow": "AAAAAgAAAJcAAAAnAw==",
        "color_blue": "AAAAAgAAAJcAAAAkAw==",
        "num_0": "AAAAAQAAAAEAAAAJAw==",
        "num_1": "AAAAAQAAAAEAAAAAAw==",
        "num_2": "AAAAAQAAAAEAAAABAw==",
        "num_3": "AAAAAQAAAAEAAAACAw==",
        "num_4": "AAAAAQAAAAEAAAADAw==",
        "num_5": "AAAAAQAAAAEAAAAEAw==",
        "num_6": "AAAAAQAAAAEAAAAFAw==",
        "num_7": "AAAAAQAAAAEAAAAGAw==",
        "num_8": "AAAAAQAAAAEAAAAHAw==",
        "num_9": "AAAAAQAAAAEAAAAIAw==",
        "num_dash": "AAAAAgAAAJcAAAAdAw==",
        "aspect_ratio": "AAAAAgAAAKQAAAA9Aw==",
        "sleep_timer": "AAAAAQAAAAEAAAA2Aw==",
    ]

    func sendCommand(_ command: String) async throws {
        if command == "turn_on" {
            _ = try? await postJSON(path: "/sony/system", body: [
                "method": "setPowerStatus",
                "id": 55,
                "params": [["status": true]],
                "version": "1.0",
            ])
            return
        }
        guard let code = Self.irccCodes[command],
              let url = URL(string: "http://\(host):\(port)/sony/IRCC") else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-sony-com:service:IRCC:1#X_SendIRCC\"", forHTTPHeaderField: "SOAPAction")
        applyAuth(to: &req)
        req.httpBody = Data(Self.buildIRCCSOAPEnvelope(code: code).utf8)
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw SonyBraviaError.notPaired
        }
    }

    // MARK: - Apps

    func fetchApps() async -> [TVApp] {
        guard let data = try? await postJSON(path: "/sony/appControl", body: [
            "method": "getApplicationList",
            "id": 60,
            "params": [],
            "version": "1.0",
        ]) else {
            return []
        }
        return Self.parseApplicationListJSON(data)
    }

    func launchApp(uri: String) async throws {
        _ = try await postJSON(path: "/sony/appControl", body: [
            "method": "setActiveApp",
            "id": 61,
            "params": [["uri": uri]],
            "version": "1.0",
        ])
    }

    // MARK: - Helpers

    private func applyAuth(to req: inout URLRequest) {
        if let psk, !psk.isEmpty {
            req.setValue(psk, forHTTPHeaderField: "X-Auth-PSK")
        }
        if let authCookie, !authCookie.isEmpty, authCookie != "authorized" {
            req.setValue(authCookie, forHTTPHeaderField: "Cookie")
        }
    }

    private func postJSON(path: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw SonyBraviaError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw SonyBraviaError.notPaired
        }
        return data
    }
}
