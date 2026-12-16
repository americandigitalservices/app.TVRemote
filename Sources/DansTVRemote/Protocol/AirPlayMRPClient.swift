import Foundation

// MARK: - Raw HTTP/RTSP Connection with Optional HAPSession Encryption

final class RawHTTPConnection: @unchecked Sendable {
    struct Response {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
    }

    private let tcp: TCPConnection
    private let hapSession = HAPSession()
    private let lock = NSLock()
    private var readBuffer = Data()
    private var waiter: CheckedContinuation<Response, Error>?

    var localIP: String { tcp.localIP }
    var remoteIP: String { tcp.host }

    init(host: String, port: UInt16) {
        self.tcp = TCPConnection(host: host, port: port, label: "airplay-rtsp")
    }

    func connect(timeoutSeconds: TimeInterval = 5.0) async throws {
        tcp.setHandlers(
            onData: { [weak self] data in self?.handleIncoming(data) },
            onClosed: { [weak self] err in self?.handleClosed(err) }
        )
        try await tcp.connect(timeoutSeconds: timeoutSeconds)
    }

    func enableEncryption(outputKey: Data, inputKey: Data) {
        lock.lock()
        hapSession.enable(outputKey: outputKey, inputKey: inputKey)
        lock.unlock()
    }

    func close() {
        tcp.close()
        handleClosed(nil)
    }

    func exchange(
        method: String,
        uri: String,
        protocolVersion: String = "HTTP/1.1",
        headers: [String: String] = [:],
        body: Data = Data()
    ) async throws -> Response {
        var req = "\(method) \(uri) \(protocolVersion)\r\n"
        var mergedHeaders = headers
        if !body.isEmpty {
            mergedHeaders["Content-Length"] = "\(body.count)"
        }
        for (k, v) in mergedHeaders {
            req += "\(k): \(v)\r\n"
        }
        req += "\r\n"

        var raw = Data(req.utf8)
        raw.append(body)

        let wire = try lock.withLock { try hapSession.encrypt(raw) }

        return try await withCheckedThrowingContinuation { cont in
            let alreadyParsed: Response? = lock.withLock {
                self.waiter = cont
                return tryParseNextResponseLocked()
            }

            if let alreadyParsed {
                lock.withLock { self.waiter = nil }
                cont.resume(returning: alreadyParsed)
                return
            }

            Task {
                do {
                    try await tcp.send(wire)
                } catch {
                    let pending: CheckedContinuation<Response, Error>? = self.lock.withLock {
                        let p = self.waiter
                        self.waiter = nil
                        return p
                    }
                    pending?.resume(throwing: error)
                }
            }
        }
    }

    private func handleIncoming(_ data: Data) {
        lock.lock()
        do {
            let plain = try hapSession.decrypt(data)
            readBuffer.append(plain)
            if let resp = tryParseNextResponseLocked(), let cont = waiter {
                waiter = nil
                lock.unlock()
                cont.resume(returning: resp)
                return
            }
        } catch {
            let cont = waiter
            waiter = nil
            lock.unlock()
            cont?.resume(throwing: error)
            return
        }
        lock.unlock()
    }

    private func handleClosed(_ error: Error?) {
        lock.lock()
        let cont = waiter
        waiter = nil
        lock.unlock()
        cont?.resume(throwing: error ?? HAPError.protocolError("AirPlay connection closed"))
    }

    private func tryParseNextResponseLocked() -> Response? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let range = readBuffer.range(of: separator) else { return nil }

        let headerData = Data(readBuffer[readBuffer.startIndex..<range.lowerBound])
        let headerStr = String(decoding: headerData, as: UTF8.self)
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { return nil }

        let parts = statusLine.split(separator: " ", maxSplits: 2)
        let code = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0

        var headers: [String: String] = [:]
        var contentLength = 0
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
                if k == "content-length", let len = Int(v) {
                    contentLength = len
                }
            }
        }

        let bodyStart = range.upperBound
        let needed = readBuffer.distance(from: readBuffer.startIndex, to: bodyStart) + contentLength
        if readBuffer.count < needed { return nil }

        let bodyEnd = readBuffer.index(bodyStart, offsetBy: contentLength)
        let body = Data(readBuffer[bodyStart..<bodyEnd])
        readBuffer.removeSubrange(readBuffer.startIndex..<bodyEnd)

        return Response(statusCode: code, headers: headers, body: body)
    }
}

// MARK: - HAP Event Channel (replies 200 OK to keep AirPlay 2 alive)

final class AirPlayEventChannel: @unchecked Sendable {
    private let tcp: TCPConnection
    private let session = HAPSession()
    private var buffer = Data()
    private let onClosed: (@Sendable () -> Void)?

    init(host: String, port: UInt16, outputKey: Data, inputKey: Data, onClosed: (@Sendable () -> Void)? = nil) {
        self.tcp = TCPConnection(host: host, port: port, label: "airplay-events")
        self.session.enable(outputKey: outputKey, inputKey: inputKey)
        self.onClosed = onClosed
    }

    func connect() async throws {
        tcp.setHandlers(
            onData: { [weak self] data in self?.handleData(data) },
            onClosed: { [weak self] _ in self?.onClosed?() }
        )
        try await tcp.connect()
    }

    func close() { tcp.close() }

    private func handleData(_ data: Data) {
        guard let plain = try? session.decrypt(data) else { return }
        buffer.append(plain)
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        while let range = buffer.range(of: sep) {
            let headerData = Data(buffer[buffer.startIndex..<range.lowerBound])
            let headerStr = String(decoding: headerData, as: UTF8.self)
            let lines = headerStr.components(separatedBy: "\r\n")
            let first = lines.first ?? "POST /event RTSP/1.0"
            let proto = first.split(separator: " ").last.map(String.init) ?? "RTSP/1.0"

            var contentLen = 0
            var cseq: String?
            for line in lines.dropFirst() {
                if let c = line.firstIndex(of: ":") {
                    let k = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                    if k == "content-length" { contentLen = Int(v) ?? 0 }
                    if k == "cseq" { cseq = v }
                }
            }

            let totalNeeded = buffer.distance(from: buffer.startIndex, to: range.upperBound) + contentLen
            if buffer.count < totalNeeded { break }
            let endIdx = buffer.index(buffer.startIndex, offsetBy: totalNeeded)
            buffer.removeSubrange(buffer.startIndex..<endIdx)

            var reply = "\(proto) 200 OK\r\nContent-Length: 0\r\nAudio-Latency: 0\r\n"
            if let cseq { reply += "CSeq: \(cseq)\r\n" }
            reply += "\r\n"
            if let encrypted = try? session.encrypt(Data(reply.utf8)) {
                tcp.sendFireAndForget(encrypted)
            }
        }
    }
}

// MARK: - HAP DataStream Channel (MRP Protobuf Tunnel)

final class AirPlayDataStreamChannel: @unchecked Sendable {
    private static let headerLen = 32
    private let tcp: TCPConnection
    private let session = HAPSession()
    private let lock = NSLock()
    private var buffer = Data()
    private var sendSeqNo: UInt64 = UInt64.random(in: 0x1_0000_0000...0x1_FFFF_FFFF)
    private let onProtobuf: (Data) -> Void
    private let onClosed: (@Sendable () -> Void)?

    init(
        host: String,
        port: UInt16,
        outputKey: Data,
        inputKey: Data,
        onProtobuf: @escaping (Data) -> Void,
        onClosed: (@Sendable () -> Void)? = nil
    ) {
        self.tcp = TCPConnection(host: host, port: port, label: "airplay-datastream")
        self.session.enable(outputKey: outputKey, inputKey: inputKey)
        self.onProtobuf = onProtobuf
        self.onClosed = onClosed
    }

    func connect() async throws {
        tcp.setHandlers(
            onData: { [weak self] data in self?.handleData(data) },
            onClosed: { [weak self] _ in self?.onClosed?() }
        )
        try await tcp.connect()
    }

    func close() { tcp.close() }

    func sendProtobuf(_ pbData: Data) {
        let framed = ProtoVarint.encode(pbData.count) + pbData
        let dict: [String: Any] = ["params": ["data": framed]]
        guard let plistPayload = try? PropertyListSerialization.data(
            fromPropertyList: dict, format: .binary, options: 0
        ) else { return }

        lock.lock()
        let seq = sendSeqNo
        sendSeqNo += 1
        let msg = encodeDataFrame(
            messageType: Data("sync".utf8) + Data(repeating: 0, count: 8),
            command: Data("comm".utf8),
            seqno: seq,
            payload: plistPayload
        )
        let encrypted = try? session.encrypt(msg)
        lock.unlock()

        if let encrypted {
            tcp.sendFireAndForget(encrypted)
        }
    }

    private func encodeDataFrame(messageType: Data, command: Data, seqno: UInt64, payload: Data) -> Data {
        var out = Data()
        var totalSize = UInt32(Self.headerLen + payload.count).bigEndian
        var seqBE = seqno.bigEndian
        var pad: UInt32 = 0
        withUnsafeBytes(of: &totalSize) { out.append(contentsOf: $0) }
        out.append(messageType.prefix(12))
        if messageType.count < 12 { out.append(Data(repeating: 0, count: 12 - messageType.count)) }
        out.append(command.prefix(4))
        if command.count < 4 { out.append(Data(repeating: 0, count: 4 - command.count)) }
        withUnsafeBytes(of: &seqBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &pad) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    private func handleData(_ data: Data) {
        lock.lock()
        guard let plain = try? session.decrypt(data) else {
            lock.unlock()
            return
        }
        buffer.append(plain)

        var decodedProtos: [Data] = []
        var repliesToSend: [Data] = []

        while buffer.count >= Self.headerLen {
            let b = [UInt8](buffer.prefix(Self.headerLen))
            let totalSize = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
            guard totalSize >= Self.headerLen else {
                buffer.removeAll()
                break
            }
            if buffer.count < totalSize { break }

            let msgType = Data(b[4..<16])
            var seqno: UInt64 = 0
            for i in 0..<8 { seqno = (seqno << 8) | UInt64(b[20 + i]) }

            let start = buffer.startIndex
            let payload = Data(buffer[(start + Self.headerLen)..<(start + totalSize)])
            buffer = Data(buffer.dropFirst(totalSize))

            if !payload.isEmpty,
               let plist = try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil) as? [String: Any],
               let params = plist["params"] as? [String: Any],
               let pbBlob = params["data"] as? Data {
                decodedProtos.append(contentsOf: splitProtobufs(pbBlob))
            }

            if msgType.starts(with: Data("sync".utf8)) {
                let rply = encodeDataFrame(
                    messageType: Data("rply".utf8) + Data(repeating: 0, count: 8),
                    command: Data(repeating: 0, count: 4),
                    seqno: seqno,
                    payload: Data()
                )
                if let enc = try? session.encrypt(rply) {
                    repliesToSend.append(enc)
                }
            }
        }
        lock.unlock()

        for enc in repliesToSend {
            tcp.sendFireAndForget(enc)
        }
        for pb in decodedProtos {
            onProtobuf(pb)
        }
    }

    private func splitProtobufs(_ blob: Data) -> [Data] {
        var result: [Data] = []
        var remaining = blob
        while !remaining.isEmpty {
            if remaining.first == 0x08 {
                result.append(remaining)
                break
            }
            guard let (len, rest) = ProtoVarint.decode(from: remaining), rest.count >= len else {
                break
            }
            result.append(Data(rest.prefix(len)))
            remaining = Data(rest.dropFirst(len))
        }
        return result
    }
}

// MARK: - AirPlay 2 + MRP Client

actor AirPlayMRPClient {
    private static let airPlayHeaders: [String: String] = [
        "User-Agent": "AirPlay/320.20",
        "Connection": "keep-alive",
        "X-Apple-HKP": "3",
        "Content-Type": "application/octet-stream",
    ]

    private let host: String
    private let port: UInt16
    private var http: RawHTTPConnection?
    private var eventChannel: AirPlayEventChannel?
    private var dataChannel: AirPlayDataStreamChannel?
    private var incomingContinuation: AsyncStream<Data>.Continuation?
    private var incomingConsumerTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?

    private var rtspCSeq = 0
    private let rtspSessionId = UInt32.random(in: 1...UInt32.max)
    private let dacpId = String(format: "%016llX", UInt64.random(in: 1...UInt64.max))
    private let activeRemote = UInt32.random(in: 1...UInt32.max)

    // Pairing state
    private var pairingAuth: HAPAuthHandler?
    private var pairingSalt = Data()
    private var pairingServerPubKey = Data()

    // MRP Player state tracking
    private struct TrackedPlayer {
        var playbackState: Int64?
        var items: [MRPContentItem] = []
        var location: Int = 0
        var fallbackMetadata: MRPContentMetadata?
        var hasBeenPlaying: Bool = false
    }
    private struct TrackedClient {
        var bundleId: String
        var displayName: String?
        var activePlayerId: String = "MediaRemote-DefaultPlayer"
        var players: [String: TrackedPlayer] = [:]
    }

    private var clients: [String: TrackedClient] = [:]
    /// Authoritative system Now Playing client set ONLY by MRP `SetNowPlayingClient` (type 46).
    private var explicitNowPlayingClientId: String?
    private var activeClientBundleId: String?
    private var cachedArtworkByItemId: [String: Data] = [:]
    private var pendingArtworkItemId: String?
    private var lastQueueRequestTime: TimeInterval = 0

    private var onNowPlayingUpdate: (@Sendable (NowPlayingInfo) -> Void)?
    private var onKeyboardFocusChange: (@Sendable (Bool) -> Void)?
    private var onDisconnectHandler: (@Sendable () -> Void)?
    private var intentionalDisconnect = false

    var isConnected: Bool { dataChannel != nil }

    init(host: String, port: UInt16 = 7000) {
        self.host = host
        self.port = port
    }

    func setNowPlayingHandler(_ handler: @escaping @Sendable (NowPlayingInfo) -> Void) {
        self.onNowPlayingUpdate = handler
    }

    func setKeyboardFocusHandler(_ handler: @escaping @Sendable (Bool) -> Void) {
        self.onKeyboardFocusChange = handler
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    // MARK: - Device /info probe (works without pairing!)

    static func probeDeviceInfo(host: String, port: UInt16 = 7000, timeoutSeconds: TimeInterval = 2.0) async -> (name: String, model: String, osVersion: String, deviceId: String)? {
        let conn = RawHTTPConnection(host: host, port: port)
        defer { conn.close() }
        do {
            try await conn.connect(timeoutSeconds: timeoutSeconds)
            let resp = try await conn.exchange(
                method: "GET",
                uri: "/info",
                protocolVersion: "RTSP/1.0",
                headers: ["User-Agent": "AirPlay/550.10", "CSeq": "0"]
            )
            guard resp.statusCode == 200,
                  let plist = try? PropertyListSerialization.propertyList(from: resp.body, options: [], format: nil) as? [String: Any] else {
                return nil
            }
            let name = (plist["name"] as? String) ?? "Apple TV"
            let model = (plist["model"] as? String) ?? "Apple TV"
            let os = (plist["osVersion"] as? String) ?? (plist["sourceVersion"] as? String) ?? "tvOS"
            let devId = (plist["deviceID"] as? String) ?? (plist["macAddress"] as? String) ?? host
            return (name, model, os, devId)
        } catch {
            return nil
        }
    }

    // MARK: - AirPlay HAP Pair-Setup

    func startPairing() async throws {
        disconnect()
        let conn = RawHTTPConnection(host: host, port: port)
        try await conn.connect()
        self.http = conn

        let auth = HAPAuthHandler()
        auth.initialize()
        self.pairingAuth = auth

        // Trigger 4-digit PIN on Apple TV
        _ = try await conn.exchange(method: "POST", uri: "/pair-pin-start", headers: Self.airPlayHeaders)

        let m1 = TLV8.write([
            (.method, Data([0x00])),
            (.seqNo, Data([0x01])),
        ])
        let resp = try await conn.exchange(method: "POST", uri: "/pair-setup", headers: Self.airPlayHeaders, body: m1)
        let tlv = TLV8.read(resp.body)
        if let err = tlv[TLVTag.error.rawValue]?.first {
            throw HAPError.authenticationFailed("AirPlay pairing error 0x\(String(format: "%02X", err))")
        }
        guard let salt = tlv[TLVTag.salt.rawValue],
              let pubKey = tlv[TLVTag.publicKey.rawValue] else {
            throw HAPError.authenticationFailed("Missing salt/public key in AirPlay M2")
        }
        self.pairingSalt = salt
        self.pairingServerPubKey = pubKey
    }

    func finishPairing(pin: String, displayName: String = "Dan's TV Remote") async throws -> HAPCredentials {
        guard let auth = pairingAuth, let conn = http else {
            throw HAPError.protocolError("AirPlay pairing not started")
        }
        defer {
            self.pairingAuth = nil
            disconnect()
        }

        let (pubKey, proof) = try auth.step1And2(
            pin: pin,
            serverPublicKey: pairingServerPubKey,
            salt: pairingSalt
        )
        let m3 = TLV8.write([
            (.seqNo, Data([0x03])),
            (.publicKey, pubKey),
            (.proof, proof),
        ])
        let m4Resp = try await conn.exchange(method: "POST", uri: "/pair-setup", headers: Self.airPlayHeaders, body: m3)
        let m4TLV = TLV8.read(m4Resp.body)
        if let err = m4TLV[TLVTag.error.rawValue]?.first {
            throw HAPError.authenticationFailed("AirPlay PIN rejected (0x\(String(format: "%02X", err)))")
        }

        let encryptedM5 = try auth.step3(displayName: displayName)
        let m5 = TLV8.write([
            (.seqNo, Data([0x05])),
            (.encryptedData, encryptedM5),
        ])
        let m6Resp = try await conn.exchange(method: "POST", uri: "/pair-setup", headers: Self.airPlayHeaders, body: m5)
        let m6TLV = TLV8.read(m6Resp.body)
        if let err = m6TLV[TLVTag.error.rawValue]?.first {
            throw HAPError.authenticationFailed("AirPlay M6 failed (0x\(String(format: "%02X", err)))")
        }
        guard let encryptedM6 = m6TLV[TLVTag.encryptedData.rawValue] else {
            throw HAPError.authenticationFailed("Missing M6 encrypted data")
        }
        return try auth.step4(encryptedData: encryptedM6)
    }

    // MARK: - Connect AirPlay 2 + MRP Tunnel

    func connect(credentials: HAPCredentials) async throws {
        disconnect()
        intentionalDisconnect = false
        let conn = RawHTTPConnection(host: host, port: port)
        try await conn.connect()
        self.http = conn

        // 1. AirPlay HAP Pair-Verify
        let auth = HAPAuthHandler(pairingId: credentials.clientId)
        let (_, verifyPub) = auth.initialize()

        let m1 = TLV8.write([
            (.seqNo, Data([0x01])),
            (.publicKey, verifyPub),
        ])
        let m2Resp = try await conn.exchange(method: "POST", uri: "/pair-verify", headers: Self.airPlayHeaders, body: m1)
        let m2TLV = TLV8.read(m2Resp.body)
        guard let serverPub = m2TLV[TLVTag.publicKey.rawValue],
              let encryptedM2 = m2TLV[TLVTag.encryptedData.rawValue] else {
            throw HAPError.authenticationFailed("AirPlay pair-verify M2 failed (status \(m2Resp.statusCode))")
        }

        let encryptedM3 = try auth.verify1(
            credentials: credentials,
            serverPublicKey: serverPub,
            encrypted: encryptedM2
        )
        let m3 = TLV8.write([
            (.seqNo, Data([0x03])),
            (.encryptedData, encryptedM3),
        ])
        let m4Resp = try await conn.exchange(method: "POST", uri: "/pair-verify", headers: Self.airPlayHeaders, body: m3)
        guard m4Resp.statusCode == 200 else {
            throw HAPError.authenticationFailed("AirPlay pair-verify M4 failed (status \(m4Resp.statusCode))")
        }

        // Enable HAPSession encryption on RTSP control socket
        let (ctrlOut, ctrlIn) = auth.verify2(
            salt: "Control-Salt",
            outputInfo: "Control-Write-Encryption-Key",
            inputInfo: "Control-Read-Encryption-Key"
        )
        conn.enableEncryption(outputKey: ctrlOut, inputKey: ctrlIn)

        // 2. RTSP SETUP (Event Channel)
        let hostName = PlatformDevice.localizedName
        #if os(macOS)
        let osName = "Mac OS X"
        let osVersion = "14.0"
        #else
        let osName = "iOS"
        let osVersion = "17.0"
        #endif
        let setup1Plist: [String: Any] = [
            "isRemoteControlOnly": true,
            "osName": osName,
            "sourceVersion": "550.10",
            "timingProtocol": "None",
            "model": PlatformDevice.companionModel,
            "deviceID": DeviceIdentity.localMAC,
            "osVersion": osVersion,
            "osBuildVersion": "23A344",
            "macAddress": DeviceIdentity.localMAC,
            "sessionUUID": UUID().uuidString.uppercased(),
            "name": hostName,
        ]
        let setup1Resp = try await rtspExchange(method: "SETUP", bodyPlist: setup1Plist)
        guard let eventPort = setup1Resp["eventPort"] as? Int else {
            throw HAPError.protocolError("AirPlay SETUP did not return eventPort")
        }

        // Note: Events read/write info are intentionally reversed (matches pyatv)
        let (evOut, evIn) = auth.verify2(
            salt: "Events-Salt",
            outputInfo: "Events-Read-Encryption-Key",
            inputInfo: "Events-Write-Encryption-Key"
        )
        let evChannel = AirPlayEventChannel(
            host: host,
            port: UInt16(eventPort),
            outputKey: evOut,
            inputKey: evIn,
            onClosed: { [weak self] in
                Task { await self?.handleUnexpectedDrop(reason: "event channel closed") }
            }
        )
        try await evChannel.connect()
        self.eventChannel = evChannel

        // 3. RTSP RECORD
        _ = try await rtspExchange(method: "RECORD", bodyPlist: nil)

        // 4. RTSP SETUP (DataStream Channel for MRP)
        let seed = UInt64.random(in: 1...(UInt64.max / 2))
        let setup2Plist: [String: Any] = [
            "streams": [[
                "controlType": 2,
                "channelID": UUID().uuidString.uppercased(),
                "seed": seed,
                "clientUUID": UUID().uuidString.uppercased(),
                "type": 130,
                "wantsDedicatedSocket": true,
                "clientTypeUUID": "1910A70F-DBC0-4242-AF95-115DB30604E1",
            ]]
        ]
        let setup2Resp = try await rtspExchange(method: "SETUP", bodyPlist: setup2Plist)
        guard let streams = setup2Resp["streams"] as? [[String: Any]],
              let dataPort = streams.first?["dataPort"] as? Int else {
            throw HAPError.protocolError("AirPlay SETUP did not return dataPort")
        }

        let (dsOut, dsIn) = auth.verify2(
            salt: "DataStream-Salt\(seed)",
            outputInfo: "DataStream-Output-Encryption-Key",
            inputInfo: "DataStream-Input-Encryption-Key"
        )
        // Process incoming MRP protobufs strictly in FIFO wire order so initial-connect
        // state bursts (SetNowPlayingClient, UpdateClient, SetState, SetNowPlayingPlayer)
        // never race across concurrent Tasks.
        let (pbStream, pbContinuation) = AsyncStream<Data>.makeStream()
        self.incomingContinuation = pbContinuation
        self.incomingConsumerTask = Task { [weak self] in
            for await pbData in pbStream {
                guard let self else { break }
                await self.handleMRPProtobuf(pbData)
            }
        }
        let dsChannel = AirPlayDataStreamChannel(
            host: host,
            port: UInt16(dataPort),
            outputKey: dsOut,
            inputKey: dsIn,
            onProtobuf: { pbData in
                pbContinuation.yield(pbData)
            },
            onClosed: { [weak self] in
                Task { await self?.handleUnexpectedDrop(reason: "data stream closed") }
            }
        )
        try await dsChannel.connect()
        self.dataChannel = dsChannel

        // 5. Start RTSP /feedback keepalive every 2s
        startFeedbackLoop()

        // 6. MRP Handshake over DataStreamChannel
        let clientIdStr = String(decoding: credentials.clientId, as: UTF8.self)
        dsChannel.sendProtobuf(MRPMessageBuilder.deviceInfo(name: hostName, clientIdentifier: clientIdStr))
        try? await Task.sleep(nanoseconds: 150_000_000)
        dsChannel.sendProtobuf(MRPMessageBuilder.setConnectionStateConnected())
        dsChannel.sendProtobuf(MRPMessageBuilder.clientUpdatesConfig())
        dsChannel.sendProtobuf(MRPMessageBuilder.getKeyboardSession())
        // Request the current playback queue immediately in case media is already playing/paused
        try? await Task.sleep(nanoseconds: 150_000_000)
        dsChannel.sendProtobuf(MRPMessageBuilder.playbackQueueRequest(location: 0))
    }

    func disconnect() {
        intentionalDisconnect = true
        feedbackTask?.cancel()
        feedbackTask = nil
        incomingContinuation?.finish()
        incomingContinuation = nil
        incomingConsumerTask?.cancel()
        incomingConsumerTask = nil
        dataChannel?.close()
        dataChannel = nil
        eventChannel?.close()
        eventChannel = nil
        http?.close()
        http = nil
        clients.removeAll()
        explicitNowPlayingClientId = nil
        activeClientBundleId = nil
        cachedArtworkByItemId.removeAll()
    }

    private func handleUnexpectedDrop(reason: String) {
        guard !intentionalDisconnect, dataChannel != nil || http != nil else { return }
        AppLog.airplay.info("AirPlay/MRP dropped (\(reason, privacy: .public)) for \(self.host, privacy: .public)")
        let handler = onDisconnectHandler
        disconnect()
        handler?()
    }

    func seek(to seconds: Int) {
        dataChannel?.sendProtobuf(MRPMessageBuilder.seekToPosition(Double(seconds)))
    }

    /// Toggles hardware mute via HDMI-CEC (Consumer Page 0x0C, Mute 0xE2).
    func toggleMute() async {
        guard let dc = dataChannel else { return }
        dc.sendProtobuf(MRPMessageBuilder.sendHIDEvent(usagePage: 0x0C, usage: 0xE2, down: true))
        try? await Task.sleep(nanoseconds: 50_000_000)
        dc.sendProtobuf(MRPMessageBuilder.sendHIDEvent(usagePage: 0x0C, usage: 0xE2, down: false))
    }

    func sendMediaCommand(_ commandId: Int64) {
        dataChannel?.sendProtobuf(MRPMessageBuilder.sendMediaCommand(commandId))
    }

    func requestCurrentArtwork() {
        guard let clientId = explicitNowPlayingClientId ?? activeClientBundleId,
              let client = clients[clientId],
              let player = client.players[client.activePlayerId] else { return }
        dataChannel?.sendProtobuf(MRPMessageBuilder.playbackQueueRequest(location: player.location))
    }

    // MARK: - RTSP Helpers

    private func rtspExchange(method: String, uri: String? = nil, bodyPlist: [String: Any]?) async throws -> [String: Any] {
        guard let http else { throw HAPError.protocolError("AirPlay not connected") }
        let cseq = rtspCSeq
        rtspCSeq += 1

        var headers: [String: String] = [
            "User-Agent": "AirPlay/550.10",
            "CSeq": "\(cseq)",
            "DACP-ID": dacpId,
            "Active-Remote": "\(activeRemote)",
            "Client-Instance": dacpId,
        ]
        var body = Data()
        if let bodyPlist {
            headers["Content-Type"] = "application/x-apple-binary-plist"
            body = try PropertyListSerialization.data(fromPropertyList: bodyPlist, format: .binary, options: 0)
        }

        let targetURI = uri ?? "rtsp://\(http.localIP)/\(rtspSessionId)"
        let resp = try await http.exchange(
            method: method,
            uri: targetURI,
            protocolVersion: "RTSP/1.0",
            headers: headers,
            body: body
        )
        guard resp.statusCode == 200 else {
            throw HAPError.protocolError("RTSP \(method) failed with status \(resp.statusCode)")
        }
        if !resp.body.isEmpty,
           let dict = try? PropertyListSerialization.propertyList(from: resp.body, options: [], format: nil) as? [String: Any] {
            return dict
        }
        return [:]
    }

    private func startFeedbackLoop() {
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { break }
                do {
                    _ = try await self.rtspExchange(method: "POST", uri: "/feedback", bodyPlist: nil)
                    consecutiveFailures = 0
                } catch {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 3 {
                        await self.handleUnexpectedDrop(reason: "feedback failed 3x")
                        break
                    }
                }
            }
        }
    }

    // MARK: - MRP Incoming Protobuf Handling

    func handleMRPProtobuf(_ data: Data) {
        let msg = ProtoReader(data: data)
        guard let rawType = msg.first(1)?.intValue,
              let msgType = MRPMessageType(rawValue: rawType) else {
            return
        }

        switch msgType {
        case .setState:
            if let innerData = msg.first(9)?.dataValue {
                handleSetState(innerData)
            }
        case .updateContentItem:
            if let innerData = msg.first(60)?.dataValue {
                handleUpdateContentItem(innerData)
            }
        case .updateContentItemArtwork:
            if let innerData = msg.first(61)?.dataValue {
                handleUpdateContentItem(innerData)
            }
        case .setNowPlayingClient:
            if let innerData = msg.first(50)?.dataValue {
                let r = ProtoReader(data: innerData)
                if let clientData = r.first(1)?.dataValue {
                    let cr = ProtoReader(data: clientData)
                    if let bundle = cr.first(2)?.stringValue, !Self.isIgnoredBundleId(bundle) {
                        let name = cr.first(7)?.stringValue
                        ensureClient(bundleId: bundle, displayName: name)
                        explicitNowPlayingClientId = bundle
                        activeClientBundleId = bundle
                        emitNowPlaying()
                    }
                }
            }
        case .setNowPlayingPlayer:
            if let innerData = msg.first(51)?.dataValue {
                let r = ProtoReader(data: innerData)
                if let pathData = r.first(1)?.dataValue {
                    let path = MRPPlayerPath.parse(pathData)
                    guard !Self.isIgnoredBundleId(path.clientBundleId) else { break }
                    ensureClient(bundleId: path.clientBundleId, displayName: path.clientDisplayName)
                    // SetNowPlayingPlayer selects the active player *within* path.clientBundleId;
                    // it does NOT change the system's active Now Playing client (only SetNowPlayingClient does).
                    clients[path.clientBundleId]?.activePlayerId = path.playerId
                    emitNowPlaying()
                }
            }
        case .updateClient:
            if let innerData = msg.first(59)?.dataValue {
                let r = ProtoReader(data: innerData)
                if let clientData = r.first(1)?.dataValue {
                    let cr = ProtoReader(data: clientData)
                    if let bundle = cr.first(2)?.stringValue, !Self.isIgnoredBundleId(bundle) {
                        ensureClient(bundleId: bundle, displayName: cr.first(7)?.stringValue)
                        emitNowPlaying()
                    }
                }
            }
        case .removeClient:
            if let innerData = msg.first(57)?.dataValue {
                let r = ProtoReader(data: innerData)
                if let clientData = r.first(1)?.dataValue,
                   let bundle = ProtoReader(data: clientData).first(2)?.stringValue {
                    clients.removeValue(forKey: bundle)
                    if explicitNowPlayingClientId == bundle { explicitNowPlayingClientId = nil }
                    if activeClientBundleId == bundle { activeClientBundleId = nil }
                    emitNowPlaying()
                }
            }
        case .removePlayer:
            if let innerData = msg.first(58)?.dataValue {
                let r = ProtoReader(data: innerData)
                if let pathData = r.first(1)?.dataValue {
                    let path = MRPPlayerPath.parse(pathData)
                    clients[path.clientBundleId]?.players.removeValue(forKey: path.playerId)
                    emitNowPlaying()
                }
            }
        case .keyboardMessage:
            if let innerData = msg.first(28)?.dataValue {
                let r = ProtoReader(data: innerData)
                // state: 1 = Unknown, 2 = NotEditing, 3 = DidBeginEditing, 4 = Editing, 5 = TextDidChange, 6 = DidEndEditing
                if let state = r.first(1)?.intValue {
                    let focused = (state == 3 || state == 4 || state == 5)
                    onKeyboardFocusChange?(focused)
                }
            }
        default:
            break
        }
    }

    private static func isIgnoredBundleId(_ bundleId: String) -> Bool {
        bundleId.isEmpty
            || bundleId == "$(PRODUCT_BUNDLE_IDENTIFIER)"
            || bundleId.hasPrefix("$(")
    }

    private func ensureClient(bundleId: String, displayName: String?) {
        guard !Self.isIgnoredBundleId(bundleId) else { return }
        if var existing = clients[bundleId] {
            if let displayName, !displayName.isEmpty { existing.displayName = displayName }
            clients[bundleId] = existing
        } else {
            clients[bundleId] = TrackedClient(bundleId: bundleId, displayName: displayName)
        }
    }

    private func handleSetState(_ data: Data) {
        let r = ProtoReader(data: data)
        let path: MRPPlayerPath
        if let pathData = r.first(9)?.dataValue {
            path = MRPPlayerPath.parse(pathData)
        } else if let activeBundle = explicitNowPlayingClientId ?? activeClientBundleId {
            path = MRPPlayerPath(clientBundleId: activeBundle, clientDisplayName: nil, playerId: "MediaRemote-DefaultPlayer", playerDisplayName: nil)
        } else {
            return
        }

        guard !Self.isIgnoredBundleId(path.clientBundleId) else { return }
        let displayName = path.clientDisplayName ?? r.first(5)?.stringValue
        ensureClient(bundleId: path.clientBundleId, displayName: displayName)
        if explicitNowPlayingClientId == nil && activeClientBundleId == nil {
            activeClientBundleId = path.clientBundleId
        }

        var player = clients[path.clientBundleId]?.players[path.playerId] ?? TrackedPlayer()
        if let pbState = r.first(6)?.intValue {
            player.playbackState = pbState
            if pbState == 1 {
                player.hasBeenPlaying = true
                activeClientBundleId = path.clientBundleId
                clients[path.clientBundleId]?.activePlayerId = path.playerId
            } else if pbState == 2, path.clientBundleId != "com.apple.TVMusic" {
                // Only promote a Paused client when tvOS has not explicitly declared a Now Playing
                // client (or explicitly declared this client). When tvOS explicitly sets
                // SetNowPlayingClient to com.apple.TVMusic (Home Screen idle) or another app,
                // suspended background apps reporting playbackState=2 must not hijack activeClientBundleId.
                if explicitNowPlayingClientId == nil || explicitNowPlayingClientId == path.clientBundleId {
                    if activeClientBundleId == nil || activeClientBundleId == "com.apple.TVMusic" {
                        activeClientBundleId = path.clientBundleId
                    }
                }
                clients[path.clientBundleId]?.activePlayerId = path.playerId
            } else if pbState == 3 {
                player.hasBeenPlaying = false
            }
        }
        if let npInfoData = r.first(1)?.dataValue {
            let parsed = MRPContentMetadata.parseNowPlayingInfo(npInfoData)
            if var existing = player.fallbackMetadata {
                existing.merge(from: parsed)
                player.fallbackMetadata = existing
            } else {
                player.fallbackMetadata = parsed
            }
        }
        if let queueData = r.first(3)?.dataValue {
            let qr = ProtoReader(data: queueData)
            if let loc = qr.first(1)?.intValue { player.location = Int(loc) }
            let rawItems = qr.all(2).compactMap(\.dataValue).map(MRPContentItem.parse)
            if !rawItems.isEmpty {
                let existingById = Dictionary(player.items.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
                player.items = rawItems.map { item in
                    var merged = item
                    if let prev = existingById[item.identifier] {
                        var combinedMeta = prev.metadata
                        combinedMeta.merge(from: item.metadata)
                        merged.metadata = combinedMeta
                        if merged.artworkData == nil || merged.artworkData?.isEmpty == true {
                            merged.artworkData = prev.artworkData
                        }
                    }
                    if let art = merged.artworkData, !art.isEmpty {
                        cachedArtworkByItemId[merged.identifier] = art
                    }
                    return merged
                }
                if !path.playerId.isEmpty {
                    clients[path.clientBundleId]?.activePlayerId = path.playerId
                }
            }
        }
        clients[path.clientBundleId]?.players[path.playerId] = player

        // If playback is active/paused but queue items haven't arrived yet, request the playback queue
        let now = ProcessInfo.processInfo.systemUptime
        if player.items.isEmpty,
           let pb = player.playbackState, (pb == 1 || pb == 2 || pb == 4 || pb == 5),
           now - lastQueueRequestTime >= 1.5 {
            lastQueueRequestTime = now
            dataChannel?.sendProtobuf(MRPMessageBuilder.playbackQueueRequest(location: player.location))
        }

        // If artwork is available for current item and not yet cached, request it
        let currentItemForArt: MRPContentItem? = {
            if player.location >= 0, player.location < player.items.count {
                return player.items[player.location]
            }
            return player.items.first
        }()
        if let current = currentItemForArt,
           current.metadata.artworkAvailable == true,
           cachedArtworkByItemId[current.identifier] == nil,
           pendingArtworkItemId != current.identifier {
            pendingArtworkItemId = current.identifier
            dataChannel?.sendProtobuf(MRPMessageBuilder.playbackQueueRequest(location: player.location))
        }

        emitNowPlaying()
    }

    private func handleUpdateContentItem(_ data: Data) {
        let r = ProtoReader(data: data)
        let updatedItems = r.all(1).compactMap(\.dataValue).map(MRPContentItem.parse)
        guard !updatedItems.isEmpty else { return }

        let targetBundle: String
        let targetPlayer: String
        if let pathData = r.first(2)?.dataValue {
            let path = MRPPlayerPath.parse(pathData)
            targetBundle = path.clientBundleId
            targetPlayer = path.playerId
        } else if let activeBundle = explicitNowPlayingClientId ?? activeClientBundleId {
            targetBundle = activeBundle
            targetPlayer = clients[activeBundle]?.activePlayerId ?? "MediaRemote-DefaultPlayer"
        } else {
            return
        }

        guard !Self.isIgnoredBundleId(targetBundle) else { return }

        ensureClient(bundleId: targetBundle, displayName: nil)
        guard var client = clients[targetBundle] else { return }
        var player = client.players[targetPlayer] ?? TrackedPlayer()

        for upd in updatedItems {
            if let art = upd.artworkData, !art.isEmpty {
                cachedArtworkByItemId[upd.identifier] = art
            }
            if let idx = player.items.firstIndex(where: { $0.identifier == upd.identifier }) {
                player.items[idx].metadata.merge(from: upd.metadata)
                if let art = upd.artworkData, !art.isEmpty {
                    player.items[idx].artworkData = art
                }
            } else if player.items.isEmpty {
                player.items = [upd]
                player.location = 0
            } else {
                player.items.append(upd)
            }
        }
        client.players[targetPlayer] = player
        clients[targetBundle] = client

        let currentItemForArt: MRPContentItem? = {
            if player.location >= 0, player.location < player.items.count {
                return player.items[player.location]
            }
            return player.items.first
        }()
        if let current = currentItemForArt,
           current.metadata.artworkAvailable == true,
           cachedArtworkByItemId[current.identifier] == nil,
           pendingArtworkItemId != current.identifier {
            pendingArtworkItemId = current.identifier
            dataChannel?.sendProtobuf(MRPMessageBuilder.playbackQueueRequest(location: player.location))
        }

        emitNowPlaying()
    }

    private func emitNowPlaying() {
        let info = buildNowPlayingSnapshot()
        onNowPlayingUpdate?(info)
    }

    private func resolvePlayerAndMeta(for client: TrackedClient) -> (player: TrackedPlayer?, item: MRPContentItem?, meta: MRPContentMetadata?, state: String) {
        let primaryPlayer = client.players[client.activePlayerId]
            ?? client.players["MediaRemote-DefaultPlayer"]
            ?? client.players.values.first
        let player: TrackedPlayer? = {
            if let p = primaryPlayer, !p.items.isEmpty || p.fallbackMetadata != nil || p.playbackState == 1 || p.playbackState == 2 {
                return p
            }
            return client.players.values.first(where: { !$0.items.isEmpty || $0.fallbackMetadata != nil || $0.playbackState == 1 || $0.playbackState == 2 }) ?? primaryPlayer
        }()

        let currentItem: MRPContentItem? = {
            guard let p = player else { return nil }
            if p.location >= 0, p.location < p.items.count {
                return p.items[p.location]
            }
            return p.items.first
        }()

        let meta: MRPContentMetadata? = {
            if var itemMeta = currentItem?.metadata {
                if let fb = player?.fallbackMetadata {
                    var combined = fb
                    combined.merge(from: itemMeta)
                    itemMeta = combined
                }
                return itemMeta
            }
            return player?.fallbackMetadata
        }()

        let stateStr: String = {
            switch player?.playbackState {
            case 1: return "Playing"
            case 2:
                // com.apple.TVMusic is always registered as tvOS's default system client in state 2 with no metadata when idle.
                // Third-party apps like Netflix send playbackState=2 with no metadata when genuinely Paused.
                if client.bundleId == "com.apple.TVMusic" {
                    return (meta != nil || player?.hasBeenPlaying == true) ? "Paused" : "Idle"
                }
                return "Paused"
            case 3: return "Stopped"
            case 4: return "Loading"
            case 5: return "Seeking"
            default: return "Idle"
            }
        }()

        return (player, currentItem, meta, stateStr)
    }

    func buildNowPlayingSnapshot() -> NowPlayingInfo {
        let idleSnapshot = NowPlayingInfo(
            connected: isConnected,
            title: nil, artist: nil, album: nil,
            mediaType: nil, deviceState: "Idle",
            position: nil, totalTime: nil,
            appName: nil, appId: nil,
            artworkBase64: nil, error: nil
        )

        let isActivelyPlayingState: (String) -> Bool = { state in
            state == "Playing" || state == "Loading" || state == "Seeking"
        }

        // Choose the authoritative client:
        // 1. When tvOS explicitly declared a non-default Now Playing client via SetNowPlayingClient,
        //    trust it unless a DIFFERENT client is actively Playing/Loading/Seeking. Never let
        //    suspended background apps sitting in playbackState=2 (e.g. YouTube/Fandango) hijack it.
        // 2. When no explicit non-TVMusic client is set (nil or default idle com.apple.TVMusic),
        //    prefer any actively Playing/Loading/Seeking client, then activeClientBundleId if Paused,
        //    then any Paused client with metadata/playback history (or any non-TVMusic Paused client
        //    when no explicit client was declared yet).
        var chosenBundle: String?

        if let explicit = explicitNowPlayingClientId,
           explicit != "com.apple.TVMusic",
           let explicitClient = clients[explicit] {
            let explicitState = resolvePlayerAndMeta(for: explicitClient).state
            if isActivelyPlayingState(explicitState) || explicitState == "Paused" {
                chosenBundle = explicit
            } else if let playing = clients.values.first(where: {
                $0.bundleId != explicit && isActivelyPlayingState(resolvePlayerAndMeta(for: $0).state)
            }) {
                chosenBundle = playing.bundleId
            } else {
                // During the initial connect burst, SetNowPlayingClient arrives milliseconds before
                // UpdateClient/SetState for that bundle. Wait cleanly as Idle instead of flashing
                // a raw bundle ID or falling back to a stale background Paused app.
                if explicitClient.displayName == nil && explicitClient.players.isEmpty {
                    return idleSnapshot
                }
                chosenBundle = explicit
            }
        } else {
            if let active = activeClientBundleId,
               let activeClient = clients[active],
               isActivelyPlayingState(resolvePlayerAndMeta(for: activeClient).state) {
                chosenBundle = active
            } else if let playing = clients.values.first(where: {
                isActivelyPlayingState(resolvePlayerAndMeta(for: $0).state)
            }) {
                chosenBundle = playing.bundleId
            } else if let active = activeClientBundleId,
                      let activeClient = clients[active],
                      resolvePlayerAndMeta(for: activeClient).state == "Paused" {
                chosenBundle = active
            } else if let pausedWithContent = clients.values
                .sorted(by: { $0.bundleId < $1.bundleId })
                .first(where: {
                    guard $0.bundleId != "com.apple.TVMusic" else { return false }
                    let resolved = resolvePlayerAndMeta(for: $0)
                    return resolved.state == "Paused" && (resolved.meta != nil || resolved.player?.hasBeenPlaying == true)
                }) {
                chosenBundle = pausedWithContent.bundleId
            } else if explicitNowPlayingClientId == nil,
                      let pausedAny = clients.values
                        .sorted(by: { $0.bundleId < $1.bundleId })
                        .first(where: {
                            $0.bundleId != "com.apple.TVMusic" && resolvePlayerAndMeta(for: $0).state == "Paused"
                        }) {
                chosenBundle = pausedAny.bundleId
            } else {
                chosenBundle = explicitNowPlayingClientId ?? activeClientBundleId
            }
        }

        guard let bundle = chosenBundle,
              let client = clients[bundle] else {
            return idleSnapshot
        }

        let (_, currentItem, meta, stateStr) = resolvePlayerAndMeta(for: client)

        // Don't show tvOS's default idle Music client as if the user opened Music
        if (stateStr == "Idle" || stateStr == "Stopped"),
           bundle == "com.apple.TVMusic",
           meta == nil {
            return idleSnapshot
        }

        let totalSec: Int? = {
            guard let d = meta?.duration, !d.isNaN, d > 0 else { return nil }
            return Int(d)
        }()

        let posSec: Int? = {
            guard let ts = meta?.elapsedTimeTimestamp, ts > 0 else { return meta?.elapsedTime.map(Int.init) }
            let base = meta?.elapsedTime ?? 0
            let rate = Double(meta?.playbackRate ?? 0)
            if stateStr == "Playing" && rate > 0.01 {
                let refDate = Date(timeIntervalSinceReferenceDate: ts)
                let diff = Date().timeIntervalSince(refDate)
                let computed = max(0, base + diff * rate)
                if let total = totalSec { return min(total, Int(computed)) }
                return Int(computed)
            }
            return Int(max(0, base))
        }()

        let artData = currentItem?.artworkData ?? currentItem.flatMap { cachedArtworkByItemId[$0.identifier] }
        let artB64 = artData?.base64EncodedString()

        return NowPlayingInfo(
            connected: true,
            title: meta?.title,
            artist: meta?.trackArtistName ?? meta?.seriesName ?? meta?.subtitle,
            album: meta?.albumName,
            mediaType: meta?.mediaType == 1 ? "Music" : (meta?.mediaType == 2 ? "Video" : "Unknown"),
            deviceState: stateStr,
            position: posSec,
            totalTime: totalSec,
            appName: client.displayName ?? bundle,
            appId: bundle,
            artworkBase64: artB64,
            error: nil
        )
    }
}
