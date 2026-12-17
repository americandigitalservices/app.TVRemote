import Foundation
import CryptoKit

// MARK: - Philips JointSpace Errors & Models (HTTP :1925 v1–v5 & HTTPS :1926 v6 / Titan OS)

enum PhilipsTVError: LocalizedError {
    case invalidURL
    case notPaired
    case pairingFailed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Philips TV address"
        case .notPaired: return "Philips TV is not paired"
        case .pairingFailed(let msg): return "Philips TV pairing failed: \(msg)"
        case .requestFailed(let msg): return "Philips TV error: \(msg)"
        }
    }
}

struct PhilipsDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let apiVersion: Int
    let port: UInt16
    let requiresPairing: Bool
    let macAddress: String?
}

// MARK: - Philips JointSpace Client (v1–v5 Saphi HTTP :1925 + v6 Android/Titan OS HTTPS :1926)

actor PhilipsTVClient {
    let host: String
    let port: UInt16
    let apiVersion: Int
    let useHTTPS: Bool

    /// Publicly documented Philips JointSpace v6 companion pairing HMAC secret.
    private static let pairingSecretBase64 = "ZmVay1EQVFOaZhwQ4Kv81ypLAZNczV9sG4KkseXWn1NEk6cXmPKO/MCa9sryslvLCFMnNe4Z4CPXzToowvhHvA=="

    private let session: URLSession
    private let trustDelegate: LocalLANTrustDelegate
    private var digestUsername: String?
    private var digestPassword: String?
    private var pendingDeviceId: String?
    private var pendingAuthKey: String?
    private var pendingTimestamp: Int64?

    init(host: String, port: UInt16 = 1926, apiVersion: Int = 6) {
        self.host = host
        self.port = port
        self.useHTTPS = (port == 1926)
        self.apiVersion = apiVersion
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

    private var baseURLString: String {
        "\(useHTTPS ? "https" : "http")://\(host):\(port)/\(apiVersion)"
    }

    // MARK: - Discovery Probe & Parsers (Testable)

    static func probeDeviceInfo(host: String, timeoutSeconds: TimeInterval = 1.6) async -> PhilipsDeviceInfo? {
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { probeSession.invalidateAndCancel() }

        let attempts: [(scheme: String, port: UInt16, ver: Int)] = [
            ("https", 1926, 6),
            ("http", 1925, 6),
            ("http", 1925, 1),
        ]
        for a in attempts {
            guard let url = URL(string: "\(a.scheme)://\(host):\(a.port)/\(a.ver)/system") else { continue }
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse {
                if http.statusCode == 200,
                   let parsed = parseSystemJSON(data, host: host, probedPort: a.port, fallbackVersion: a.ver) {
                    return parsed
                }
                // HTTP 401 Digest challenge on :1926/6/system confirms secured Philips JointSpace v6 / Titan OS
                if http.statusCode == 401, a.port == 1926,
                   let authHeader = http.value(forHTTPHeaderField: "WWW-Authenticate"),
                   authHeader.localizedCaseInsensitiveContains("Digest") {
                    return PhilipsDeviceInfo(
                        id: "philips-\(host)",
                        name: "Philips TV (\(host))",
                        model: "Philips Smart TV",
                        os: "JointSpace v6",
                        apiVersion: 6,
                        port: 1926,
                        requiresPairing: true,
                        macAddress: nil
                    )
                }
            }
        }
        return nil
    }

    static func parseSystemJSON(
        _ data: Data,
        host: String,
        probedPort: UInt16,
        fallbackVersion: Int
    ) -> PhilipsDeviceInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // Philips /system always includes at least one of api_version, menulanguage, serialnumber, or featuring
        let hasPhilipsMarker = root["api_version"] != nil
            || root["featuring"] != nil
            || root["menulanguage"] != nil
            || ((root["os_type"] as? String) != nil)
        guard hasPhilipsMarker else { return nil }

        let name = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (root["model"] as? String) ?? "Philips Smart TV"
        let serial = (root["serialnumber"] as? String) ?? (root["serialnumber_encrypted"] as? String)
        let apiDict = root["api_version"] as? [String: Any]
        let major = (apiDict?["major"] as? Int) ?? fallbackVersion
        let osType = (root["os_type"] as? String) ?? (major >= 6 ? "JointSpace v\(major)" : "Saphi")

        let featuring = root["featuring"] as? [String: Any]
        let sysFeatures = featuring?["systemfeatures"] as? [String: Any]
        let secured = (sysFeatures?["secured_transport"] as? String)?.lowercased() == "true"
        let pairingType = (sysFeatures?["pairing_type"] as? String)?.lowercased() ?? ""
        let requiresPairing = secured || pairingType.contains("digest") || probedPort == 1926
        let effectivePort: UInt16 = requiresPairing ? 1926 : probedPort

        let displayOS: String
        if osType.lowercased().contains("titan") {
            displayOS = "Titan OS"
        } else if osType.lowercased().contains("android") {
            displayOS = "Philips Android TV"
        } else if osType.lowercased().contains("linux") && major >= 6 {
            displayOS = "Titan OS / JointSpace"
        } else {
            displayOS = osType.isEmpty ? "JointSpace v\(major)" : osType
        }

        return PhilipsDeviceInfo(
            id: serial.map { "philips-\($0)" } ?? "philips-\(host)",
            name: (name?.isEmpty == false ? name! : "Philips TV"),
            model: model,
            os: displayOS,
            apiVersion: major,
            port: effectivePort,
            requiresPairing: requiresPairing,
            macAddress: nil
        )
    }

    // MARK: - Cryptographic Helpers (Testable)

    /// Computes JointSpace v6 pairing `auth_signature = base64(HMAC-SHA1(secret, "\(timestamp)\(pin)"))`.
    static func computePairingSignature(timestamp: Int64, pin: String) -> String? {
        guard let secret = Data(base64Encoded: pairingSecretBase64) else { return nil }
        let msg = Data("\(timestamp)\(pin)".utf8)
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: SymmetricKey(data: secret))
        return Data(mac).base64EncodedString()
    }

    /// Builds an RFC 2617 HTTP Digest `Authorization` header for a `WWW-Authenticate: Digest ...` challenge.
    static func buildDigestAuthorizationHeader(
        wwwAuthenticate: String,
        username: String,
        password: String,
        method: String,
        uri: String,
        cnonce: String? = nil,
        nc: String = "00000001"
    ) -> String? {
        let params = parseDigestChallenge(wwwAuthenticate)
        guard let realm = params["realm"], let nonce = params["nonce"] else { return nil }
        let qop = params["qop"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.first
        let opaque = params["opaque"]
        let clientNonce = cnonce ?? String(format: "%08x%08x", UInt32.random(in: 0...UInt32.max), UInt32.random(in: 0...UInt32.max))

        let ha1 = md5Hex("\(username):\(realm):\(password)")
        let ha2 = md5Hex("\(method.uppercased()):\(uri)")
        let response: String
        if let qop, !qop.isEmpty {
            response = md5Hex("\(ha1):\(nonce):\(nc):\(clientNonce):\(qop):\(ha2)")
        } else {
            response = md5Hex("\(ha1):\(nonce):\(ha2)")
        }

        var parts = [
            "username=\"\(username)\"",
            "realm=\"\(realm)\"",
            "nonce=\"\(nonce)\"",
            "uri=\"\(uri)\"",
            "response=\"\(response)\"",
        ]
        if let qop, !qop.isEmpty {
            parts.append("qop=\(qop)")
            parts.append("nc=\(nc)")
            parts.append("cnonce=\"\(clientNonce)\"")
        }
        if let opaque {
            parts.append("opaque=\"\(opaque)\"")
        }
        return "Digest " + parts.joined(separator: ", ")
    }

    static func parseDigestChallenge(_ header: String) -> [String: String] {
        var result: [String: String] = [:]
        let body = header.replacingOccurrences(of: "Digest ", with: "", options: [.caseInsensitive, .anchored])
        let regex = try? NSRegularExpression(pattern: #"(\w+)=(?:"([^"]*)"|([^,\s]+))"#)
        let ns = body as NSString
        for match in regex?.matches(in: body, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            let valRange = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 3)
            result[key] = ns.substring(with: valRange)
        }
        return result
    }

    private static func md5Hex(_ input: String) -> String {
        Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Key Mapping & Apps Parsing (Testable)

    static func mapCommandToKey(_ command: String) -> String? {
        switch command {
        case "up": return "CursorUp"
        case "down": return "CursorDown"
        case "left": return "CursorLeft"
        case "right": return "CursorRight"
        case "select": return "Confirm"
        case "menu": return "Back"
        case "home": return "Home"
        case "home_hold", "info": return "Options"
        case "settings_menu": return "Options"
        case "exit": return "Exit"
        case "volume_up": return "VolumeUp"
        case "volume_down": return "VolumeDown"
        case "mute": return "Mute"
        case "turn_off", "turn_on": return "Standby"
        case "play_pause": return "PlayPause"
        case "play": return "Play"
        case "pause": return "Pause"
        case "stop": return "Stop"
        case "skip_backward": return "Rewind"
        case "skip_forward": return "FastForward"
        case "channel_up": return "ChannelStepUp"
        case "channel_down": return "ChannelStepDown"
        case "channel_prev": return "Previous"
        case "input_source": return "Source"
        case "guide": return "TVGuide"
        case "captions": return "Subtitle"
        case "color_red": return "RedColour"
        case "color_green": return "GreenColour"
        case "color_yellow": return "YellowColour"
        case "color_blue": return "BlueColour"
        case "num_0": return "Digit0"
        case "num_1": return "Digit1"
        case "num_2": return "Digit2"
        case "num_3": return "Digit3"
        case "num_4": return "Digit4"
        case "num_5": return "Digit5"
        case "num_6": return "Digit6"
        case "num_7": return "Digit7"
        case "num_8": return "Digit8"
        case "num_9": return "Digit9"
        default: return nil
        }
    }

    static func parseApplicationsJSON(_ data: Data) -> [TVApp] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["applications"] as? [[String: Any]] else { return [] }
        var apps: [TVApp] = []
        var seen = Set<String>()
        for entry in list {
            guard let id = entry["id"] as? String, !id.isEmpty, !seen.contains(id) else { continue }
            seen.insert(id)
            let label = (entry["label"] as? String) ?? id
            apps.append(TVApp(id: id, name: label))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Auth, Pairing & Control

    func configureCredentials(username: String?, password: String?) {
        self.digestUsername = username
        self.digestPassword = password
    }

    /// Requests a 4-digit PIN to appear on the Philips JointSpace v6 / Titan OS screen.
    func startPairing() async throws {
        let deviceId = "danstv_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        let devicePayload: [String: Any] = [
            "device_name": "Dan's TV Remote",
            "device_os": "iOS",
            "app_name": "Dan's TV Remote",
            "type": "native",
            "app_id": "danstvremote",
            "id": String(deviceId)
        ]
        let body: [String: Any] = [
            "scope": ["read", "write", "control"],
            "device": devicePayload
        ]
        let (data, status) = try await performRequest(method: "POST", relativePath: "/pair/request", jsonBody: body, authenticated: false)
        guard (200...299).contains(status),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let authKey = dict["auth_key"] as? String else {
            throw PhilipsTVError.pairingFailed("TV did not return pairing challenge (HTTP \(status))")
        }
        let tsNum = (dict["timestamp"] as? NSNumber)?.int64Value ?? 0
        self.pendingDeviceId = String(deviceId)
        self.pendingAuthKey = authKey
        self.pendingTimestamp = tsNum
    }

    /// Verifies the 4-digit PIN using HMAC-SHA1 + Digest Auth and returns `(username, password)` for persistence.
    func finishPairing(pin: String) async throws -> (username: String, password: String) {
        guard let deviceId = pendingDeviceId,
              let authKey = pendingAuthKey,
              let timestamp = pendingTimestamp,
              let signature = Self.computePairingSignature(timestamp: timestamp, pin: pin.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PhilipsTVError.pairingFailed("Pairing session expired — please retry")
        }
        self.digestUsername = deviceId
        self.digestPassword = authKey

        let body: [String: Any] = [
            "auth": [
                "auth_AppId": "1",
                "pin": pin.trimmingCharacters(in: .whitespacesAndNewlines),
                "auth_timestamp": timestamp,
                "auth_signature": signature
            ],
            "device": [
                "device_name": "Dan's TV Remote",
                "device_os": "iOS",
                "app_name": "Dan's TV Remote",
                "type": "native",
                "app_id": "danstvremote",
                "id": deviceId
            ]
        ]
        let (_, status) = try await performRequest(method: "POST", relativePath: "/pair/grant", jsonBody: body, authenticated: true)
        guard (200...299).contains(status) else {
            self.digestUsername = nil
            self.digestPassword = nil
            throw PhilipsTVError.pairingFailed("PIN rejected by Philips TV (HTTP \(status))")
        }
        AppLog.philips.info("Paired Philips JointSpace TV at \(self.host):\(self.port)")
        return (deviceId, authKey)
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        let (_, status) = try await performRequest(method: "POST", relativePath: "/input/key", jsonBody: ["key": key], authenticated: useHTTPS)
        if status == 401 {
            throw PhilipsTVError.notPaired
        }
        guard (200...299).contains(status) else {
            throw PhilipsTVError.requestFailed("HTTP \(status)")
        }
    }

    func fetchApps() async -> [TVApp] {
        guard let (data, status) = try? await performRequest(method: "GET", relativePath: "/applications", jsonBody: nil, authenticated: useHTTPS),
              status == 200 else {
            return []
        }
        return Self.parseApplicationsJSON(data)
    }

    func launchApp(appId: String) async throws {
        let body: [String: Any] = [
            "intent": [
                "component": ["packageName": appId, "className": ""],
                "action": "android.intent.action.MAIN"
            ]
        ]
        _ = try await performRequest(method: "POST", relativePath: "/activities/launch", jsonBody: body, authenticated: useHTTPS)
    }

    private func performRequest(
        method: String,
        relativePath: String,
        jsonBody: [String: Any]?,
        authenticated: Bool
    ) async throws -> (Data, Int) {
        let fullURI = "/\(apiVersion)\(relativePath)"
        guard let url = URL(string: "\(baseURLString)\(relativePath)") else {
            throw PhilipsTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw PhilipsTVError.requestFailed("No HTTP response")
        }
        if http.statusCode == 401, authenticated,
           let user = digestUsername, let pass = digestPassword,
           let challenge = http.value(forHTTPHeaderField: "WWW-Authenticate"),
           let authHeader = Self.buildDigestAuthorizationHeader(
               wwwAuthenticate: challenge,
               username: user,
               password: pass,
               method: method,
               uri: fullURI
           ) {
            var authedReq = req
            authedReq.setValue(authHeader, forHTTPHeaderField: "Authorization")
            let (data2, resp2) = try await session.data(for: authedReq)
            let code2 = (resp2 as? HTTPURLResponse)?.statusCode ?? 0
            return (data2, code2)
        }
        return (data, http.statusCode)
    }
}
