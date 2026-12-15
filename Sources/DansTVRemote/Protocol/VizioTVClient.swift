import Foundation

// MARK: - Vizio SmartCast Models & Errors

enum VizioTVError: LocalizedError {
    case invalidURL
    case notPaired
    case pairingFailed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Vizio TV address"
        case .notPaired: return "Vizio TV is not paired"
        case .pairingFailed(let msg): return "Vizio pairing failed: \(msg)"
        case .requestFailed(let msg): return "Vizio TV error: \(msg)"
        }
    }
}

struct VizioDeviceInfo: Equatable {
    let id: String
    let name: String
    let modelName: String
    let port: UInt16
}

struct VizioKeyCode: Equatable {
    let codeset: Int
    let code: Int
}

// MARK: - Vizio SmartCast HTTPS REST Client

actor VizioTVClient {
    let host: String
    let port: UInt16

    private let session: URLSession
    private let trustDelegate: LocalLANTrustDelegate
    private let deviceClientId: String
    private var authToken: String?
    private var pairingReqToken: Int?
    private var pairingChallengeType: Int = 1

    init(host: String, port: UInt16 = 7345) {
        self.host = host
        self.port = port
        self.deviceClientId = DeviceIdentity.localMAC.replacingOccurrences(of: ":", with: "")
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

    // MARK: - Probe & Parsers (Testable)

    static func parseDeviceInfoJSON(_ data: Data, host: String, port: UInt16) -> VizioDeviceInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["ITEMS"] as? [[String: Any]],
              let first = items.first,
              let val = first["VALUE"] as? [String: Any] else {
            return nil
        }
        let name = (val["NAME"] as? String) ?? (first["NAME"] as? String) ?? "Vizio TV"
        let model = (val["MODEL_NAME"] as? String) ?? "Vizio SmartCast TV"
        let serial = (val["SERIAL_NUMBER"] as? String) ?? "vizio-\(host)"
        return VizioDeviceInfo(id: serial, name: name, modelName: model, port: port)
    }

    static func probeDeviceInfo(host: String, timeoutSeconds: TimeInterval = 1.2) async -> VizioDeviceInfo? {
        let delegate = LocalLANTrustDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { probeSession.invalidateAndCancel() }

        for port: UInt16 in [7345, 9000] {
            guard let url = URL(string: "https://\(host):\(port)/state/device/deviceinfo") else { continue }
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let info = parseDeviceInfoJSON(data, host: host, port: port) {
                return info
            }
        }
        return nil
    }

    // MARK: - Pairing (4-digit PIN)

    func setAuthToken(_ token: String) {
        self.authToken = token
    }

    func startPairing() async throws {
        guard let url = URL(string: "https://\(host):\(port)/pairing/start") else {
            throw VizioTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "DEVICE_ID": deviceClientId,
            "DEVICE_NAME": "Dan's TV Remote",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = root["ITEM"] as? [String: Any],
              let reqToken = item["PAIRING_REQ_TOKEN"] as? Int else {
            throw VizioTVError.pairingFailed("TV did not start pairing session")
        }
        self.pairingReqToken = reqToken
        self.pairingChallengeType = (item["CHALLENGE_TYPE"] as? Int) ?? 1
    }

    func finishPairing(pin: String) async throws -> String {
        guard let reqToken = pairingReqToken else {
            throw VizioTVError.pairingFailed("Missing pairing request token")
        }
        guard let url = URL(string: "https://\(host):\(port)/pairing/pair") else {
            throw VizioTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "DEVICE_ID": deviceClientId,
            "CHALLENGE_TYPE": pairingChallengeType,
            "RESPONSE_VALUE": pin.trimmingCharacters(in: .whitespacesAndNewlines),
            "PAIRING_REQ_TOKEN": reqToken,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = root["ITEM"] as? [String: Any],
              let token = item["AUTH_TOKEN"] as? String, !token.isEmpty else {
            throw VizioTVError.pairingFailed("PIN rejected by Vizio TV")
        }
        self.authToken = token
        self.pairingReqToken = nil
        return token
    }

    // MARK: - Key Commands

    static func mapCommandToKeyCode(_ command: String) -> VizioKeyCode? {
        switch command {
        case "up": return VizioKeyCode(codeset: 3, code: 8)
        case "down": return VizioKeyCode(codeset: 3, code: 0)
        case "left": return VizioKeyCode(codeset: 3, code: 1)
        case "right": return VizioKeyCode(codeset: 3, code: 7)
        case "select": return VizioKeyCode(codeset: 3, code: 2)
        case "menu": return VizioKeyCode(codeset: 4, code: 0)
        case "home": return VizioKeyCode(codeset: 4, code: 3)
        case "home_hold": return VizioKeyCode(codeset: 4, code: 8)
        case "play_pause", "play": return VizioKeyCode(codeset: 2, code: 3)
        case "pause": return VizioKeyCode(codeset: 2, code: 2)
        case "skip_backward": return VizioKeyCode(codeset: 2, code: 1)
        case "skip_forward": return VizioKeyCode(codeset: 2, code: 0)
        case "volume_up": return VizioKeyCode(codeset: 5, code: 1)
        case "volume_down": return VizioKeyCode(codeset: 5, code: 0)
        case "mute": return VizioKeyCode(codeset: 5, code: 4)
        case "turn_off": return VizioKeyCode(codeset: 11, code: 0)
        case "turn_on": return VizioKeyCode(codeset: 11, code: 1)
        case "input_source": return VizioKeyCode(codeset: 7, code: 1)
        case "channel_up": return VizioKeyCode(codeset: 8, code: 1)
        case "channel_down": return VizioKeyCode(codeset: 8, code: 0)
        case "channel_prev": return VizioKeyCode(codeset: 8, code: 2)
        case "settings_menu": return VizioKeyCode(codeset: 4, code: 8)
        case "info": return VizioKeyCode(codeset: 4, code: 6)
        case "exit": return VizioKeyCode(codeset: 9, code: 0)
        case "captions": return VizioKeyCode(codeset: 4, code: 4)
        case "stop": return VizioKeyCode(codeset: 2, code: 2)
        default: return nil
        }
    }

    func sendCommand(_ command: String) async throws {
        guard let token = authToken, !token.isEmpty else {
            throw VizioTVError.notPaired
        }
        guard let kc = Self.mapCommandToKeyCode(command),
              let url = URL(string: "https://\(host):\(port)/key_command/") else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "AUTH")
        let body: [String: Any] = [
            "KEYLIST": [[
                "CODESET": kc.codeset,
                "CODE": kc.code,
                "ACTION": "KEYPRESS",
            ]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw VizioTVError.notPaired
        }
    }

    // MARK: - SmartCast Apps

    struct SmartCastAppSpec {
        let app: TVApp
        let appId: String
        let nameSpace: Int
    }

    static let curatedAppSpecs: [SmartCastAppSpec] = [
        SmartCastAppSpec(app: TVApp(id: "vizio:netflix", name: "Netflix"), appId: "1", nameSpace: 3),
        SmartCastAppSpec(app: TVApp(id: "vizio:youtube", name: "YouTube"), appId: "1", nameSpace: 5),
        SmartCastAppSpec(app: TVApp(id: "vizio:prime", name: "Prime Video"), appId: "4", nameSpace: 2),
        SmartCastAppSpec(app: TVApp(id: "vizio:disney", name: "Disney+"), appId: "75", nameSpace: 4),
        SmartCastAppSpec(app: TVApp(id: "vizio:appletv", name: "Apple TV"), appId: "100", nameSpace: 4),
        SmartCastAppSpec(app: TVApp(id: "vizio:hulu", name: "Hulu"), appId: "3", nameSpace: 2),
        SmartCastAppSpec(app: TVApp(id: "vizio:max", name: "Max"), appId: "42", nameSpace: 4),
        SmartCastAppSpec(app: TVApp(id: "vizio:peacock", name: "Peacock"), appId: "68", nameSpace: 4),
        SmartCastAppSpec(app: TVApp(id: "vizio:paramount", name: "Paramount+"), appId: "37", nameSpace: 2),
        SmartCastAppSpec(app: TVApp(id: "vizio:plex", name: "Plex"), appId: "9", nameSpace: 2),
    ]

    func fetchApps() -> [TVApp] {
        Self.curatedAppSpecs.map(\.app)
    }

    func launchApp(id: String) async throws {
        guard let token = authToken, !token.isEmpty else {
            throw VizioTVError.notPaired
        }
        guard let spec = Self.curatedAppSpecs.first(where: { $0.app.id == id }),
              let url = URL(string: "https://\(host):\(port)/app/launch") else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "AUTH")
        let body: [String: Any] = [
            "VALUE": [
                "APP_ID": spec.appId,
                "NAME_SPACE": spec.nameSpace,
                "MESSAGE": NSNull(),
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await session.data(for: req)
    }
}
