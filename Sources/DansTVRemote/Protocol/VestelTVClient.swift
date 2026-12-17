import Foundation

// MARK: - Vestel Smart Center Errors & Models (HTTP :56789 — EU Toshiba, JVC, Bush, Hitachi, Finlux)

enum VestelTVError: LocalizedError {
    case invalidURL
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Vestel TV address"
        case .requestFailed(let msg): return "Vestel TV error: \(msg)"
        }
    }
}

struct VestelDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let port: UInt16
    let macAddress: String?
}

// MARK: - Vestel Smart Center Client (HTTP :56789, Zero-Pairing)

actor VestelTVClient {
    let host: String
    let port: UInt16

    private let session: URLSession
    private var resolvedEndpointPath: String = "/apps/SmartCenter"

    init(host: String, port: UInt16 = 56789) {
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

    static func probeDeviceInfo(
        host: String,
        port: UInt16 = 56789,
        ssdpLocations: Set<String> = [],
        timeoutSeconds: TimeInterval = 1.4
    ) async -> VestelDeviceInfo? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        var ssdpInfo: VestelDeviceInfo?
        for loc in ssdpLocations {
            guard let url = URL(string: loc) else { continue }
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                let xml = String(decoding: data, as: UTF8.self)
                if let parsed = parseSSDPDescriptionXML(xml, host: host, port: port) {
                    ssdpInfo = parsed
                    break
                }
            }
        }

        // Verify the Vestel SmartCenter / DIAL remote endpoint on :56789
        for path in ["/apps/SmartCenter", "/apps/vr/remote"] {
            guard let url = URL(string: "http://\(host):\(port)\(path)") else { continue }
            if let (data, resp) = try? await probeSession.data(from: url),
               let http = resp as? HTTPURLResponse,
               (http.statusCode == 200 || http.statusCode == 204 || http.statusCode == 405) {
                let text = String(decoding: data, as: UTF8.self)
                if text.localizedCaseInsensitiveContains("SmartCenter")
                    || text.localizedCaseInsensitiveContains("vestel")
                    || text.localizedCaseInsensitiveContains("urn:dial-multiscreen-org")
                    || ssdpInfo != nil {
                    return ssdpInfo ?? VestelDeviceInfo(
                        id: "vestel-\(host)",
                        name: "Vestel Smart TV (\(host))",
                        model: "Vestel Smart Center",
                        os: "Smart Center",
                        port: port,
                        macAddress: nil
                    )
                }
            }
        }
        return nil
    }

    static func parseSSDPDescriptionXML(_ xml: String, host: String, port: UInt16 = 56789) -> VestelDeviceInfo? {
        let markers = ["Vestel", "SmartCenter", "MB1", "MB2", "Finlux", "Telefunken", "Medion", "Bush"]
        guard markers.contains(where: { xml.localizedCaseInsensitiveContains($0) }) else {
            return nil
        }
        let name = extractXMLTag("friendlyName", from: xml) ?? "Vestel Smart TV"
        let model = extractXMLTag("modelName", from: xml) ?? "Vestel Smart Center"
        let udn = extractXMLTag("UDN", from: xml) ?? "vestel-\(host)"
        return VestelDeviceInfo(
            id: udn,
            name: name,
            model: model,
            os: "Smart Center",
            port: port,
            macAddress: nil
        )
    }

    // MARK: - Key Mapping & XML Payload (Testable)

    static func buildRemoteKeyXML(code: Int) -> String {
        "<?xml version='1.0' ?><remote><key code='\(code)'/></remote>"
    }

    /// Standard Vestel RC5+1000 SmartCenter key codes.
    static func mapCommandToKeyCode(_ command: String) -> Int? {
        switch command {
        case "num_0": return 1000
        case "num_1": return 1001
        case "num_2": return 1002
        case "num_3": return 1003
        case "num_4": return 1004
        case "num_5": return 1005
        case "num_6": return 1006
        case "num_7": return 1007
        case "num_8": return 1008
        case "num_9": return 1009
        case "menu": return 1010         // Back / Return
        case "turn_off", "turn_on": return 1012
        case "mute": return 1013
        case "volume_up": return 1016
        case "volume_down": return 1017
        case "info": return 1018
        case "down": return 1019
        case "up": return 1020
        case "left": return 1021
        case "right": return 1022
        case "play", "play_pause": return 1025
        case "skip_backward": return 1027
        case "skip_forward": return 1028
        case "captions": return 1031
        case "channel_up": return 1032
        case "channel_down": return 1033
        case "channel_prev": return 1034
        case "stop": return 1036
        case "exit": return 1037
        case "home": return 1046
        case "guide": return 1047
        case "home_hold", "settings_menu": return 1048
        case "pause": return 1049
        case "color_yellow": return 1050
        case "color_blue": return 1052
        case "select": return 1053
        case "color_green": return 1054
        case "color_red": return 1055
        case "input_source": return 1056
        default: return nil
        }
    }

    // MARK: - Command Dispatch

    func sendCommand(_ command: String) async throws {
        guard let code = Self.mapCommandToKeyCode(command) else { return }
        let xml = Self.buildRemoteKeyXML(code: code)
        let status = try await postKeyXML(xml, path: resolvedEndpointPath)
        if status == 404 {
            let alt = (resolvedEndpointPath == "/apps/SmartCenter") ? "/apps/vr/remote" : "/apps/SmartCenter"
            let altStatus = try await postKeyXML(xml, path: alt)
            if (200...299).contains(altStatus) {
                resolvedEndpointPath = alt
                return
            }
            throw VestelTVError.requestFailed("HTTP \(altStatus)")
        }
        guard (200...299).contains(status) else {
            throw VestelTVError.requestFailed("HTTP \(status)")
        }
    }

    private func postKeyXML(_ xml: String, path: String) async throws -> Int {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw VestelTVError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/plain; charset=ISO-8859-1", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(xml.utf8)
        let (_, resp) = try await session.data(for: req)
        return (resp as? HTTPURLResponse)?.statusCode ?? 0
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>", options: .caseInsensitive),
              let endRange = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}
