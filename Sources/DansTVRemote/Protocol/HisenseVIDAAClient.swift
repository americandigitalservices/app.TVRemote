import Foundation
import Network
import Security

// MARK: - Hisense VIDAA OS Models & Errors (MQTTS :36669)

enum HisenseVIDAAError: LocalizedError {
    case notConnected
    case authFailed(String)
    case pairingRequired
    case invalidHost

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Hisense VIDAA TV is not connected"
        case .authFailed(let msg): return "Hisense VIDAA authentication failed: \(msg)"
        case .pairingRequired: return "Hisense VIDAA TV requires 4-digit PIN pairing"
        case .invalidHost: return "Invalid Hisense VIDAA TV address"
        }
    }
}

struct HisenseVIDAADeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let port: UInt16
    let macAddress: String?
}

// MARK: - Minimal Pure-Swift MQTT 3.1.1 Packet Codec

enum MQTTPacketCodec {
    static func encodeRemainingLength(_ length: Int) -> Data {
        var value = max(0, length)
        var out = Data()
        repeat {
            var digit = UInt8(value % 128)
            value /= 128
            if value > 0 {
                digit |= 0x80
            }
            out.append(digit)
        } while value > 0
        return out
    }

    static func decodeRemainingLength(_ data: Data, startingAt offset: Int) -> (length: Int, bytesConsumed: Int)? {
        var multiplier = 1
        var value = 0
        var idx = offset
        while idx < data.count && (idx - offset) < 4 {
            let byte = Int(data[idx])
            value += (byte & 0x7F) * multiplier
            idx += 1
            if (byte & 0x80) == 0 {
                return (value, idx - offset)
            }
            multiplier *= 128
        }
        return nil
    }

    private static func encodeUTF8String(_ str: String) -> Data {
        let utf8 = Data(str.utf8)
        let len = UInt16(min(utf8.count, Int(UInt16.max)))
        var out = Data([UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
        out.append(utf8.prefix(Int(len)))
        return out
    }

    static func buildConnect(
        clientId: String,
        username: String,
        password: String,
        keepAlive: UInt16 = 60
    ) -> Data {
        var varHeader = Data()
        varHeader.append(encodeUTF8String("MQTT")) // Protocol Name
        varHeader.append(0x04)                     // Protocol Level 4 (MQTT 3.1.1)
        varHeader.append(0xC2)                     // Flags: Username + Password + CleanSession
        varHeader.append(UInt8((keepAlive >> 8) & 0xFF))
        varHeader.append(UInt8(keepAlive & 0xFF))

        var payload = Data()
        payload.append(encodeUTF8String(clientId))
        payload.append(encodeUTF8String(username))
        payload.append(encodeUTF8String(password))

        let body = varHeader + payload
        var packet = Data([0x10]) // CONNECT
        packet.append(encodeRemainingLength(body.count))
        packet.append(body)
        return packet
    }

    static func buildSubscribe(packetId: UInt16, topicFilter: String) -> Data {
        var body = Data([UInt8((packetId >> 8) & 0xFF), UInt8(packetId & 0xFF)])
        body.append(encodeUTF8String(topicFilter))
        body.append(0x00) // QoS 0
        var packet = Data([0x82]) // SUBSCRIBE (flags 0010 required by MQTT 3.1.1)
        packet.append(encodeRemainingLength(body.count))
        packet.append(body)
        return packet
    }

    static func buildPublish(topic: String, payload: String) -> Data {
        var body = encodeUTF8String(topic)
        body.append(Data(payload.utf8))
        var packet = Data([0x30]) // PUBLISH QoS 0
        packet.append(encodeRemainingLength(body.count))
        packet.append(body)
        return packet
    }

    static func buildPingReq() -> Data {
        Data([0xC0, 0x00])
    }

    static func buildDisconnect() -> Data {
        Data([0xE0, 0x00])
    }

    /// Returns `true` if `data` contains a valid MQTT `CONNACK` with Return Code 0 (Connection Accepted).
    static func parseConnAck(_ data: Data) -> UInt8? {
        guard data.count >= 4, data[0] == 0x20, data[1] == 0x02 else { return nil }
        return data[3]
    }

    /// Extracts `(topic, payload)` from a QoS 0 `PUBLISH` packet, if present.
    static func parsePublish(_ data: Data) -> (topic: String, payload: String)? {
        guard data.count >= 4, (data[0] & 0xF0) == 0x30 else { return nil }
        guard let (remLen, lenBytes) = decodeRemainingLength(data, startingAt: 1) else { return nil }
        let start = 1 + lenBytes
        guard data.count >= start + remLen, remLen >= 2 else { return nil }
        let topicLen = (Int(data[start]) << 8) | Int(data[start + 1])
        let topicStart = start + 2
        guard topicStart + topicLen <= start + remLen else { return nil }
        let topic = String(decoding: data[topicStart..<(topicStart + topicLen)], as: UTF8.self)
        let qos = (data[0] & 0x06) >> 1
        let payloadStart = topicStart + topicLen + (qos > 0 ? 2 : 0)
        guard payloadStart <= start + remLen else { return nil }
        let payload = String(decoding: data[payloadStart..<(start + remLen)], as: UTF8.self)
        return (topic, payload)
    }
}

// MARK: - Hisense VIDAA OS Client (MQTTS :36669)

actor HisenseVIDAAClient {
    let host: String
    let port: UInt16

    private static let defaultUsername = "hisenseservice"
    private static let defaultPassword = "multimqttservice"

    private let clientId: String
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.americandigitalservices.danstvremote.hisense")
    private var keepAliveTask: Task<Void, Never>?
    private var nextPacketId: UInt16 = 1
    private(set) var isConnected = false
    private(set) var useTLS = true

    init(host: String, port: UInt16 = 36669, clientId: String? = nil) {
        self.host = host
        self.port = port
        let macClean = DeviceIdentity.localMAC.replacingOccurrences(of: ":", with: "").lowercased()
        self.clientId = clientId ?? "RemoteApp_\(macClean)"
    }

    // MARK: - Discovery & Parsers (Testable)

    static func parseSSDPDescriptionXML(_ xml: String, host: String) -> HisenseVIDAADeviceInfo? {
        let isHisense = xml.localizedCaseInsensitiveContains("Hisense")
            || xml.localizedCaseInsensitiveContains("VIDAA")
        guard isHisense else { return nil }
        let name = extractXMLTag("friendlyName", from: xml) ?? "Hisense VIDAA TV"
        let model = extractXMLTag("modelName", from: xml) ?? "Hisense VIDAA"
        let udn = extractXMLTag("UDN", from: xml) ?? "hisense-\(host)"
        return HisenseVIDAADeviceInfo(
            id: udn,
            name: name,
            model: model,
            os: "VIDAA OS",
            port: 36669,
            macAddress: nil
        )
    }

    /// Verifies that `host:36669` accepts a Hisense VIDAA MQTT CONNECT handshake (TLS first, then plain TCP).
    static func probeMQTT(host: String, port: UInt16 = 36669, timeoutSeconds: TimeInterval = 1.6) async -> HisenseVIDAADeviceInfo? {
        guard LocalLANTrustDelegate.isPrivateLANHost(host) else { return nil }
        for tls in [true, false] {
            if await probeMQTTTransport(host: host, port: port, useTLS: tls, timeoutSeconds: timeoutSeconds) {
                return HisenseVIDAADeviceInfo(
                    id: "hisense-\(host)",
                    name: "Hisense VIDAA TV (\(host))",
                    model: "Hisense VIDAA",
                    os: "VIDAA OS",
                    port: port,
                    macAddress: nil
                )
            }
        }
        return nil
    }

    private static func probeMQTTTransport(host: String, port: UInt16, useTLS: Bool, timeoutSeconds: TimeInterval) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let params = makeNWParameters(host: host, useTLS: useTLS)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let q = DispatchQueue(label: "com.americandigitalservices.danstvremote.hisense.probe")

        return await withCheckedContinuation { cont in
            let lock = NSLock()
            var finished = false
            func finish(_ ok: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                conn.cancel()
                cont.resume(returning: ok)
            }

            q.asyncAfter(deadline: .now() + timeoutSeconds) { finish(false) }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let connectPkt = MQTTPacketCodec.buildConnect(
                        clientId: "DansTVProbe_\(Int.random(in: 1000...9999))",
                        username: defaultUsername,
                        password: defaultPassword,
                        keepAlive: 15
                    )
                    conn.send(content: connectPkt, completion: .contentProcessed { err in
                        if err != nil { finish(false); return }
                        conn.receive(minimumIncompleteLength: 4, maximumLength: 64) { data, _, _, rErr in
                            if rErr != nil { finish(false); return }
                            if let data, MQTTPacketCodec.parseConnAck(data) == 0x00 {
                                conn.send(content: MQTTPacketCodec.buildDisconnect(), completion: .contentProcessed { _ in
                                    finish(true)
                                })
                            } else {
                                finish(false)
                            }
                        }
                    })
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: q)
        }
    }

    private static func makeNWParameters(host: String, useTLS: Bool) -> NWParameters {
        guard useTLS else { return NWParameters.tcp }
        let tlsOpts = NWProtocolTLS.Options()
        let allowedPrivateLAN = LocalLANTrustDelegate.isPrivateLANHost(host)
        sec_protocol_options_set_verify_block(tlsOpts.securityProtocolOptions, { _, _, completion in
            completion(allowedPrivateLAN)
        }, DispatchQueue.global(qos: .utility))
        return NWParameters(tls: tlsOpts, tcp: NWProtocolTCP.Options())
    }

    // MARK: - Key Mapping & Curated Apps (Testable)

    static func mapCommandToKey(_ command: String) -> String? {
        switch command {
        case "up": return "KEY_UP"
        case "down": return "KEY_DOWN"
        case "left": return "KEY_LEFT"
        case "right": return "KEY_RIGHT"
        case "select": return "KEY_OK"
        case "menu": return "KEY_RETURNS"
        case "home": return "KEY_HOME"
        case "home_hold", "settings_menu": return "KEY_MENU"
        case "exit": return "KEY_EXIT"
        case "volume_up": return "KEY_VOLUMEUP"
        case "volume_down": return "KEY_VOLUMEDOWN"
        case "mute": return "KEY_MUTE"
        case "turn_off", "turn_on": return "KEY_POWER"
        case "play", "play_pause": return "KEY_PLAY"
        case "pause": return "KEY_PAUSE"
        case "stop": return "KEY_STOP"
        case "skip_backward": return "KEY_BACKS"
        case "skip_forward": return "KEY_FORWARDS"
        case "channel_up": return "KEY_CHANNELUP"
        case "channel_down": return "KEY_CHANNELDOWN"
        case "channel_prev": return "KEY_LAST"
        case "input_source": return "KEY_SOURCE"
        case "guide": return "KEY_EPG"
        case "info": return "KEY_INFO"
        case "captions": return "KEY_SUBTITLE"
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
        default: return nil
        }
    }

    static let curatedApps: [TVApp] = [
        TVApp(id: "netflix", name: "Netflix"),
        TVApp(id: "youtube", name: "YouTube"),
        TVApp(id: "amazon", name: "Prime Video"),
        TVApp(id: "disneyplus", name: "Disney+"),
        TVApp(id: "appletv", name: "Apple TV"),
        TVApp(id: "plex", name: "Plex"),
    ]

    // MARK: - Connection, Pairing & Commands

    func connect(timeoutSeconds: TimeInterval = 5.0) async throws {
        guard LocalLANTrustDelegate.isPrivateLANHost(host) else {
            throw HisenseVIDAAError.invalidHost
        }
        disconnect()
        for tls in [true, false] {
            do {
                try await openMQTTConnection(useTLS: tls, timeoutSeconds: timeoutSeconds)
                self.useTLS = tls
                self.isConnected = true
                let sub = MQTTPacketCodec.buildSubscribe(
                    packetId: nextPacketId,
                    topicFilter: "/remoteapp/mobile/\(clientId)/#"
                )
                nextPacketId &+= 1
                try? await sendRaw(sub)
                startKeepAlive()
                AppLog.hisense.info("Connected to Hisense VIDAA TV at \(self.host):\(self.port) (tls=\(tls))")
                return
            } catch {
                disconnect()
            }
        }
        throw HisenseVIDAAError.notConnected
    }

    /// Prompts the Hisense VIDAA TV to show its 4-digit pairing PIN on screen.
    func startPairing() async throws {
        if !isConnected {
            try await connect()
        }
        let topic = "/remoteapp/tv/ui_service/\(clientId)/actions/gettvstate"
        try await sendRaw(MQTTPacketCodec.buildPublish(topic: topic, payload: ""))
    }

    /// Submits the 4-digit PIN displayed on the Hisense VIDAA TV screen.
    func finishPairing(pin: String) async throws -> String {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HisenseVIDAAError.authFailed("PIN cannot be empty")
        }
        if !isConnected {
            try await connect()
        }
        let topic = "/remoteapp/tv/ui_service/\(clientId)/actions/authenticationcode"
        let payload = "{\"authNum\":\"\(trimmed)\"}"
        try await sendRaw(MQTTPacketCodec.buildPublish(topic: topic, payload: payload))
        return clientId
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        if !isConnected {
            try await connect()
        }
        let topic = "/remoteapp/tv/remote_service/\(clientId)/actions/sendkey"
        try await sendRaw(MQTTPacketCodec.buildPublish(topic: topic, payload: key))
    }

    func launchApp(appId: String) async throws {
        if !isConnected {
            try await connect()
        }
        let topic = "/remoteapp/tv/ui_service/\(clientId)/actions/launchapp"
        let payload = "{\"appId\":\"\(appId)\",\"name\":\"\(appId)\",\"url\":\"\(appId)\"}"
        try await sendRaw(MQTTPacketCodec.buildPublish(topic: topic, payload: payload))
    }

    func disconnect() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
        if let conn = connection {
            conn.send(content: MQTTPacketCodec.buildDisconnect(), completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
        connection = nil
        isConnected = false
    }

    private func openMQTTConnection(useTLS: Bool, timeoutSeconds: TimeInterval) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw HisenseVIDAAError.invalidHost
        }
        let params = Self.makeNWParameters(host: host, useTLS: useTLS)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.connection = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let lock = NSLock()
            var finished = false
            func finish(_ result: Result<Void, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                cont.resume(with: result)
            }

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(HisenseVIDAAError.notConnected))
            }

            conn.stateUpdateHandler = { [clientId] state in
                switch state {
                case .ready:
                    let pkt = MQTTPacketCodec.buildConnect(
                        clientId: clientId,
                        username: Self.defaultUsername,
                        password: Self.defaultPassword,
                        keepAlive: 60
                    )
                    conn.send(content: pkt, completion: .contentProcessed { err in
                        if let err { finish(.failure(err)); return }
                        conn.receive(minimumIncompleteLength: 4, maximumLength: 256) { data, _, _, rErr in
                            if let rErr { finish(.failure(rErr)); return }
                            if let data, MQTTPacketCodec.parseConnAck(data) == 0x00 {
                                finish(.success(()))
                            } else {
                                finish(.failure(HisenseVIDAAError.authFailed("MQTT broker rejected connection")))
                            }
                        }
                    })
                case .failed(let err):
                    finish(.failure(err))
                case .cancelled:
                    finish(.failure(HisenseVIDAAError.notConnected))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private func sendRaw(_ data: Data) async throws {
        guard let conn = connection else { throw HisenseVIDAAError.notConnected }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume(returning: ()) }
            })
        }
    }

    private func startKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard let self else { break }
                try? await self.sendRaw(MQTTPacketCodec.buildPingReq())
            }
        }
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
