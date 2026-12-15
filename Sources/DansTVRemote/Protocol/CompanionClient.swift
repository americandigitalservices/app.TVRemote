import Foundation

enum CompanionFrameType: UInt8 {
    case unknown = 0
    case noOp = 1
    case psStart = 3
    case psNext = 4
    case pvStart = 5
    case pvNext = 6
    case uOpack = 7
    case eOpack = 8
    case pOpack = 9
}

enum CompanionHidCommand: Int64 {
    case up = 1
    case down = 2
    case left = 3
    case right = 4
    case menu = 5
    case select = 6
    case home = 7
    case volumeUp = 8
    case volumeDown = 9
    case siri = 10
    case screensaver = 11
    case sleep = 12
    case wake = 13
    case playPause = 14
    case channelIncrement = 15
    case channelDecrement = 16
    case guide = 17
    case pageUp = 18
    case pageDown = 19
}

enum CompanionMediaCommand: Int64 {
    case play = 1
    case pause = 2
    case nextTrack = 3
    case previousTrack = 4
    case getVolume = 5
    case setVolume = 6
    case skipBy = 7
}

enum CompanionTouchPhase: Int64 {
    case press = 1
    case hold = 3
    case release = 4
    case click = 5
}

actor CompanionClient {
    private let host: String
    private let port: UInt16
    private var tcp: TCPConnection?
    private var readLoopTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var cipher: HAPChaCha20Cipher?
    private var readBuffer = Data()
    private var onDisconnectHandler: (@Sendable () -> Void)?

    // Live RTI text session cache
    private var cachedTextSessionUUID: Data?
    private var lastSentLiveText = ""

    private var nextXID: UInt64 = UInt64.random(in: 1...65000)
    private var pendingByXID: [Int64: CheckedContinuation<[String: OPACKValue], Error>] = [:]
    private var pendingByFrame: [UInt8: CheckedContinuation<[String: OPACKValue], Error>] = [:]

    // Pairing state
    private var pairingAuth: HAPAuthHandler?
    private var pairingSalt = Data()
    private var pairingServerPubKey = Data()

    private var sessionId: UInt64 = 0
    private var baseTimestampNs: UInt64 = DispatchTime.now().uptimeNanoseconds

    var isConnected: Bool { tcp != nil }

    init(host: String, port: UInt16 = 49153) {
        self.host = host
        self.port = port
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    // MARK: - Pairing

    func startPairing() async throws {
        disconnect()
        let auth = HAPAuthHandler()
        auth.initialize()
        self.pairingAuth = auth

        try await openSocket()

        let m1TLV = TLV8.write([
            (.method, Data([0x00])),
            (.seqNo, Data([0x01])),
        ])
        let resp = try await exchangeAuth(frameType: .psStart, body: [
            "_pd": .data(m1TLV),
            "_pwTy": .int(1),
        ])
        let tlv = try extractPairingTLV(from: resp)
        guard let salt = tlv[TLVTag.salt.rawValue],
              let pubKey = tlv[TLVTag.publicKey.rawValue] else {
            throw HAPError.authenticationFailed("Missing salt or public key in Companion M2")
        }
        self.pairingSalt = salt
        self.pairingServerPubKey = pubKey
    }

    func finishPairing(pin: String, displayName: String = "Dan's TV Remote") async throws -> HAPCredentials {
        guard let auth = pairingAuth else {
            throw HAPError.protocolError("Companion pairing not started")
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

        let m3TLV = TLV8.write([
            (.seqNo, Data([0x03])),
            (.publicKey, pubKey),
            (.proof, proof),
        ])
        let m4Resp = try await exchangeAuth(frameType: .psNext, body: [
            "_pd": .data(m3TLV),
            "_pwTy": .int(1),
        ])
        _ = try extractPairingTLV(from: m4Resp)

        let encryptedM5 = try auth.step3(displayName: displayName)
        let m5TLV = TLV8.write([
            (.seqNo, Data([0x05])),
            (.encryptedData, encryptedM5),
        ])
        let m6Resp = try await exchangeAuth(frameType: .psNext, body: [
            "_pd": .data(m5TLV),
            "_pwTy": .int(1),
        ])
        let m6TLV = try extractPairingTLV(from: m6Resp)
        guard let encryptedM6 = m6TLV[TLVTag.encryptedData.rawValue] else {
            throw HAPError.authenticationFailed("Missing encrypted data in Companion M6")
        }
        return try auth.step4(encryptedData: encryptedM6)
    }

    // MARK: - Connect & Session Setup

    func connect(credentials: HAPCredentials) async throws {
        disconnect()
        try await openSocket()

        let auth = HAPAuthHandler(pairingId: credentials.clientId)
        let (_, verifyPub) = auth.initialize()

        let m1TLV = TLV8.write([
            (.seqNo, Data([0x01])),
            (.publicKey, verifyPub),
        ])
        let m2Resp = try await exchangeAuth(frameType: .pvStart, body: [
            "_pd": .data(m1TLV),
            "_auTy": .int(4),
        ])
        let m2TLV = try extractPairingTLV(from: m2Resp)
        guard let serverPub = m2TLV[TLVTag.publicKey.rawValue],
              let encryptedM2 = m2TLV[TLVTag.encryptedData.rawValue] else {
            throw HAPError.authenticationFailed("Missing server key/data in Companion PV-M2")
        }

        let encryptedM3 = try auth.verify1(
            credentials: credentials,
            serverPublicKey: serverPub,
            encrypted: encryptedM2
        )
        let m3TLV = TLV8.write([
            (.seqNo, Data([0x03])),
            (.encryptedData, encryptedM3),
        ])
        let m4Resp = try await exchangeAuth(frameType: .pvNext, body: [
            "_pd": .data(m3TLV),
        ])
        _ = try? extractPairingTLV(from: m4Resp)

        let (outKey, inKey) = auth.verify2(
            salt: "",
            outputInfo: "ClientEncrypt-main",
            inputInfo: "ServerEncrypt-main"
        )
        self.cipher = HAPChaCha20Cipher(outKey: outKey, inKey: inKey, mode: .raw12Byte)

        // Companion session handshake
        let clientIdStr = String(decoding: credentials.clientId, as: UTF8.self)
        let hostName = PlatformDevice.localizedName
        _ = try await sendRequest(identifier: "_systemInfo", content: [
            "_bf": .int(0),
            "_cf": .int(512),
            "_clFl": .int(128),
            "_i": .string(clientIdStr.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()),
            "_idsID": .string(clientIdStr),
            "_pubID": .string(DeviceIdentity.localMAC),
            "_sf": .int(256),
            "_sv": .string("170.18"),
            "model": .string(PlatformDevice.companionModel),
            "name": .string(hostName),
        ])

        baseTimestampNs = DispatchTime.now().uptimeNanoseconds
        _ = try? await sendRequest(identifier: "_touchStart", content: [
            "_height": .double(1000.0),
            "_tFl": .int(0),
            "_width": .double(1000.0),
        ])

        let localSid = UInt64(UInt32.random(in: 1...UInt32.max))
        if let sidResp = try? await sendRequest(identifier: "_sessionStart", content: [
            "_srvT": .string("com.apple.tvremoteservices"),
            "_sid": .uint(localSid),
        ]),
           let remoteSid = sidResp["_c"]?.dictValue?["_sid"]?.intValue {
            self.sessionId = (UInt64(bitPattern: remoteSid) << 32) | localSid
        }

        _ = try? await sendRequest(identifier: "TVRCSessionStart", content: [
            "ProtocolVersionKey": .string("1.2"),
        ])

        if let tiResp = try? await sendRequest(identifier: "_tiStart", content: [:]),
           let tiData = tiResp["_c"]?.dictValue?["_tiD"]?.dataValue {
            self.cachedTextSessionUUID = RTIPayloadHelper.extractSessionUUID(from: tiData)
        }
        startKeepAliveLoop()
    }

    func disconnect() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
        readLoopTask?.cancel()
        readLoopTask = nil
        tcp?.close()
        tcp = nil
        cipher = nil
        cachedTextSessionUUID = nil
        lastSentLiveText = ""
        readBuffer.removeAll()

        let err = HAPError.protocolError("Companion disconnected")
        for (_, cont) in pendingByXID { cont.resume(throwing: err) }
        pendingByXID.removeAll()
        for (_, cont) in pendingByFrame { cont.resume(throwing: err) }
        pendingByFrame.removeAll()
    }

    private func startKeepAliveLoop() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, await self.isConnected else { break }
                try? await self.sendFrame(type: .noOp, payload: Data())
            }
        }
    }

    // MARK: - Remote Commands

    func sendButtonDown(_ command: CompanionHidCommand) async throws {
        _ = try await sendRequest(identifier: "_hidC", content: [
            "_hBtS": .int(1),
            "_hidC": .int(command.rawValue),
        ])
    }

    func sendButtonUp(_ command: CompanionHidCommand) async throws {
        _ = try await sendRequest(identifier: "_hidC", content: [
            "_hBtS": .int(2),
            "_hidC": .int(command.rawValue),
        ])
    }

    func pressButton(_ command: CompanionHidCommand, hold: Bool = false) async throws {
        if command == .wake || command == .sleep {
            try await sendButtonUp(command)
            return
        }
        try await sendButtonDown(command)
        try? await Task.sleep(nanoseconds: hold ? 900_000_000 : 40_000_000)
        try await sendButtonUp(command)
    }

    func sendMediaControl(_ command: CompanionMediaCommand, args: [String: OPACKValue] = [:]) async throws {
        var content = args
        content["_mcc"] = .int(command.rawValue)
        _ = try await sendRequest(identifier: "_mcc", content: content)
    }

    func swipe(startX: Int, startY: Int, endX: Int, endY: Int, durationMs: Int = 180) async throws {
        let steps = max(4, durationMs / 16)
        try await sendTouch(x: startX, y: startY, phase: .press)
        for i in 1..<steps {
            try? await Task.sleep(nanoseconds: 16_000_000)
            let t = Double(i) / Double(steps)
            let x = Int(Double(startX) + Double(endX - startX) * t)
            let y = Int(Double(startY) + Double(endY - startY) * t)
            try await sendTouch(x: x, y: y, phase: .hold)
        }
        try? await Task.sleep(nanoseconds: 16_000_000)
        try await sendTouch(x: endX, y: endY, phase: .release)
    }

    func sendTouch(x: Int, y: Int, phase: CompanionTouchPhase) async throws {
        let cx = max(0, min(1000, x))
        let cy = max(0, min(1000, y))
        let ns = DispatchTime.now().uptimeNanoseconds &- baseTimestampNs
        try await sendEvent(identifier: "_hidT", content: [
            "_ns": .uint(ns),
            "_tFg": .int(1),
            "_cx": .int(Int64(cx)),
            "_tPh": .int(phase.rawValue),
            "_cy": .int(Int64(cy)),
        ])
    }

    /// Streams live incremental typing (appends forward diffs; atomic replace on backspace/edit).
    func updateLiveText(_ newText: String) async throws {
        let uuid: Data
        if let cached = cachedTextSessionUUID {
            uuid = cached
        } else {
            _ = try? await sendRequest(identifier: "_tiStop", content: [:])
            let resp = try await sendRequest(identifier: "_tiStart", content: [:])
            guard let tiData = resp["_c"]?.dictValue?["_tiD"]?.dataValue,
                  let extracted = RTIPayloadHelper.extractSessionUUID(from: tiData) else {
                throw HAPError.protocolError("No active text input field on Apple TV")
            }
            cachedTextSessionUUID = extracted
            uuid = extracted
        }

        if newText.hasPrefix(lastSentLiveText) {
            let added = String(newText.dropFirst(lastSentLiveText.count))
            if !added.isEmpty {
                let payload = RTIPayloadHelper.buildInputTextPayload(sessionUUID: uuid, text: added)
                try await sendEvent(identifier: "_tiC", content: [
                    "_tiV": .int(1),
                    "_tiD": .data(payload),
                ])
            }
        } else {
            let payload = RTIPayloadHelper.buildReplaceTextPayload(sessionUUID: uuid, text: newText)
            try await sendEvent(identifier: "_tiC", content: [
                "_tiV": .int(1),
                "_tiD": .data(payload),
            ])
        }
        lastSentLiveText = newText
    }

    func resetLiveText() {
        lastSentLiveText = ""
        cachedTextSessionUUID = nil
    }

    func fetchApps() async throws -> [TVApp] {
        let resp = try await sendRequest(identifier: "FetchLaunchableApplicationsEvent", content: [:])
        guard let content = resp["_c"]?.dictValue else { return [] }
        var apps: [TVApp] = []
        for (bundleId, val) in content {
            if let name = val.stringValue {
                apps.append(TVApp(id: bundleId, name: name))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func launchApp(bundleId: String) async throws {
        let key = bundleId.contains("://") ? "_urlS" : "_bundleID"
        _ = try await sendRequest(identifier: "_launchApp", content: [
            key: .string(bundleId),
        ])
    }

    func sendText(_ text: String, clearPrevious: Bool) async throws {
        _ = try? await sendRequest(identifier: "_tiStop", content: [:])
        let resp = try await sendRequest(identifier: "_tiStart", content: [:])
        guard let tiData = resp["_c"]?.dictValue?["_tiD"]?.dataValue else {
            throw HAPError.protocolError("No active text input field on Apple TV")
        }
        guard let sessionUUID = RTIPayloadHelper.extractSessionUUID(from: tiData) else {
            throw HAPError.protocolError("Could not read RTI text session UUID")
        }

        if clearPrevious {
            let clearPayload = RTIPayloadHelper.buildClearTextPayload(sessionUUID: sessionUUID)
            try await sendEvent(identifier: "_tiC", content: [
                "_tiV": .int(1),
                "_tiD": .data(clearPayload),
            ])
        }
        if !text.isEmpty {
            let inputPayload = RTIPayloadHelper.buildInputTextPayload(sessionUUID: sessionUUID, text: text)
            try await sendEvent(identifier: "_tiC", content: [
                "_tiV": .int(1),
                "_tiD": .data(inputPayload),
            ])
        }
    }

    // MARK: - Transport & Framing

    private func openSocket() async throws {
        let conn = TCPConnection(host: host, port: port, label: "companion")
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        conn.setHandlers(
            onData: { data in
                continuation.yield(data)
            },
            onClosed: { _ in
                continuation.finish()
            }
        )
        try await conn.connect()
        self.tcp = conn
        self.readLoopTask = Task { [weak self] in
            for await chunk in stream {
                await self?.handleIncomingData(chunk)
            }
            await self?.handleSocketClosed()
        }
    }

    private func handleSocketClosed() {
        let wasConnected = tcp != nil
        if wasConnected {
            AppLog.companion.info("Companion socket closed for \(self.host, privacy: .public)")
        }
        tcp = nil
        keepAliveTask?.cancel()
        keepAliveTask = nil
        cachedTextSessionUUID = nil
        let err = HAPError.protocolError("Companion connection closed")
        for (_, cont) in pendingByXID { cont.resume(throwing: err) }
        pendingByXID.removeAll()
        for (_, cont) in pendingByFrame { cont.resume(throwing: err) }
        pendingByFrame.removeAll()
        if wasConnected {
            onDisconnectHandler?()
        }
    }

    private func exchangeAuth(frameType: CompanionFrameType, body: [String: OPACKValue]) async throws -> [String: OPACKValue] {
        let expectedReplyType: CompanionFrameType
        switch frameType {
        case .psStart: expectedReplyType = .psNext
        case .pvStart: expectedReplyType = .pvNext
        default: expectedReplyType = frameType
        }

        var payloadDict = body
        let xid = nextXID
        nextXID += 1
        payloadDict["_x"] = .uint(xid)

        try await sendFrame(type: frameType, payload: OPACK.pack(.dict(payloadDict)))
        return try await waitForFrame(type: expectedReplyType.rawValue)
    }

    private func sendRequest(identifier: String, content: [String: OPACKValue]) async throws -> [String: OPACKValue] {
        let xid = Int64(nextXID)
        nextXID += 1
        let dict: [String: OPACKValue] = [
            "_i": .string(identifier),
            "_t": .int(2), // Request
            "_c": .dict(content),
            "_x": .int(xid),
        ]
        try await sendFrame(type: .eOpack, payload: OPACK.pack(.dict(dict)))
        let resp = try await waitForXID(xid)
        if let errMsg = resp["_em"]?.stringValue {
            throw HAPError.protocolError(errMsg)
        }
        return resp
    }

    private func sendEvent(identifier: String, content: [String: OPACKValue]) async throws {
        let xid = Int64(nextXID)
        nextXID += 1
        let dict: [String: OPACKValue] = [
            "_i": .string(identifier),
            "_t": .int(1), // Event
            "_c": .dict(content),
            "_x": .int(xid),
        ]
        try await sendFrame(type: .eOpack, payload: OPACK.pack(.dict(dict)))
    }

    private func sendFrame(type: CompanionFrameType, payload: Data) async throws {
        guard let tcp else { throw HAPError.protocolError("Not connected") }
        var wireLen = payload.count
        if cipher != nil && wireLen > 0 {
            wireLen += 16
        }
        let header = Data([
            type.rawValue,
            UInt8((wireLen >> 16) & 0xFF),
            UInt8((wireLen >> 8) & 0xFF),
            UInt8(wireLen & 0xFF),
        ])
        let wirePayload: Data
        if let cipher, !payload.isEmpty {
            wirePayload = try cipher.encrypt(payload, aad: header)
        } else {
            wirePayload = payload
        }
        try await tcp.send(header + wirePayload)
    }

    private func waitForFrame(type: UInt8, timeoutSeconds: TimeInterval = 10.0) async throws -> [String: OPACKValue] {
        try await withCheckedThrowingContinuation { cont in
            pendingByFrame[type] = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.expireFrameWaiter(type: type)
            }
        }
    }

    private func expireFrameWaiter(type: UInt8) {
        if let cont = pendingByFrame.removeValue(forKey: type) {
            AppLog.companion.warning("Companion auth frame \(type) timed out")
            cont.resume(throwing: HAPError.protocolError("Timed out waiting for Apple TV response"))
        }
    }

    private func waitForXID(_ xid: Int64, timeoutSeconds: TimeInterval = 5.0) async throws -> [String: OPACKValue] {
        try await withCheckedThrowingContinuation { cont in
            pendingByXID[xid] = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.expireXIDWaiter(xid)
            }
        }
    }

    private func expireXIDWaiter(_ xid: Int64) {
        if let cont = pendingByXID.removeValue(forKey: xid) {
            AppLog.companion.warning("Companion request xid=\(xid) timed out")
            cont.resume(throwing: HAPError.protocolError("Apple TV request timed out"))
        }
    }

    private func handleIncomingData(_ data: Data) {
        readBuffer.append(data)
        while readBuffer.count >= 4 {
            let start = readBuffer.startIndex
            let b0 = readBuffer[start]
            let b1 = readBuffer[start + 1]
            let b2 = readBuffer[start + 2]
            let b3 = readBuffer[start + 3]
            let payloadLen = (Int(b1) << 16) | (Int(b2) << 8) | Int(b3)
            let totalLen = 4 + payloadLen
            if readBuffer.count < totalLen { break }

            let header = Data(readBuffer[start..<(start + 4)])
            var payload = Data(readBuffer[(start + 4)..<(start + totalLen)])
            readBuffer.removeSubrange(start..<(start + totalLen))

            do {
                if let cipher, !payload.isEmpty {
                    payload = try cipher.decrypt(payload, aad: header)
                }
                if !payload.isEmpty,
                   let unpacked = try OPACK.unpack(payload).dictValue {
                    dispatchFrame(type: b0, dict: unpacked)
                }
            } catch {
                // Fail any pending auth waiter on decryption error
                if let cont = pendingByFrame.removeValue(forKey: b0) {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func dispatchFrame(type: UInt8, dict: [String: OPACKValue]) {
        if let cont = pendingByFrame.removeValue(forKey: type) {
            cont.resume(returning: dict)
            return
        }
        if let msgType = dict["_t"]?.intValue, msgType == 3, // Response
           let xid = dict["_x"]?.intValue,
           let cont = pendingByXID.removeValue(forKey: xid) {
            cont.resume(returning: dict)
        }
    }

    private func extractPairingTLV(from dict: [String: OPACKValue]) throws -> [UInt8: Data] {
        guard let pd = dict["_pd"]?.dataValue else {
            throw HAPError.authenticationFailed("Missing _pd pairing data")
        }
        let tlv = TLV8.read(pd)
        if let errBytes = tlv[TLVTag.error.rawValue], let code = errBytes.first {
            throw HAPError.authenticationFailed("Apple TV rejected pairing (error code 0x\(String(format: "%02X", code)))")
        }
        return tlv
    }
}

// MARK: - RTI KeyedArchiver Binary Plist Helper for Apple TV Keyboard Input

enum RTIPayloadHelper {
    /// Extracts the 16-byte sessionUUID from Apple TV's NSKeyedArchiver _tiD binary plist.
    static func extractSessionUUID(from bplistData: Data) -> Data? {
        guard let plist = try? PropertyListSerialization.propertyList(
            from: bplistData, options: [], format: nil
        ) as? [String: Any],
              let objects = plist["$objects"] as? [Any] else {
            return nil
        }
        // Look for NS.uuidbytes in any archived NSUUID object (or directly in $objects)
        for obj in objects {
            if let dict = obj as? [String: Any],
               let uuidBytes = dict["NS.uuidbytes"] as? Data,
               uuidBytes.count == 16 {
                return uuidBytes
            }
        }
        // Fallback: check for raw 16-byte Data in $objects referenced by sessionUUID
        for obj in objects {
            if let data = obj as? Data, data.count == 16 {
                return data
            }
        }
        return nil
    }

    static func buildClearTextPayload(sessionUUID: Data) -> Data {
        var b = BinaryPlistWriter()
        let root: BPValue = .dict([
            "$version": .int(100000),
            "$archiver": .string("RTIKeyedArchiver"),
            "$top": .dict(["textOperations": .uid(1)]),
            "$objects": .array([
                .string("$null"),
                .dict([
                    "$class": .uid(7),
                    "targetSessionUUID": .uid(5),
                    "keyboardOutput": .uid(2),
                    "textToAssert": .uid(4),
                ]),
                .dict(["$class": .uid(3)]),
                .dict([
                    "$classname": .string("TIKeyboardOutput"),
                    "$classes": .array([.string("TIKeyboardOutput"), .string("NSObject")]),
                ]),
                .string(""),
                .dict([
                    "NS.uuidbytes": .data(sessionUUID),
                    "$class": .uid(6),
                ]),
                .dict([
                    "$classname": .string("NSUUID"),
                    "$classes": .array([.string("NSUUID"), .string("NSObject")]),
                ]),
                .dict([
                    "$classname": .string("RTITextOperations"),
                    "$classes": .array([.string("RTITextOperations"), .string("NSObject")]),
                ]),
            ]),
        ])
        return b.write(root)
    }

    static func buildInputTextPayload(sessionUUID: Data, text: String) -> Data {
        var b = BinaryPlistWriter()
        let root: BPValue = .dict([
            "$version": .int(100000),
            "$archiver": .string("RTIKeyedArchiver"),
            "$top": .dict(["textOperations": .uid(1)]),
            "$objects": .array([
                .string("$null"),
                .dict([
                    "keyboardOutput": .uid(2),
                    "$class": .uid(7),
                    "targetSessionUUID": .uid(5),
                ]),
                .dict([
                    "insertionText": .uid(3),
                    "$class": .uid(4),
                ]),
                .string(text),
                .dict([
                    "$classname": .string("TIKeyboardOutput"),
                    "$classes": .array([.string("TIKeyboardOutput"), .string("NSObject")]),
                ]),
                .dict([
                    "NS.uuidbytes": .data(sessionUUID),
                    "$class": .uid(6),
                ]),
                .dict([
                    "$classname": .string("NSUUID"),
                    "$classes": .array([.string("NSUUID"), .string("NSObject")]),
                ]),
                .dict([
                    "$classname": .string("RTITextOperations"),
                    "$classes": .array([.string("RTITextOperations"), .string("NSObject")]),
                ]),
            ]),
        ])
        return b.write(root)
    }

    /// Atomically clears and replaces the text field in one RTITextOperations event (no flashing on backspace).
    static func buildReplaceTextPayload(sessionUUID: Data, text: String) -> Data {
        var b = BinaryPlistWriter()
        let root: BPValue = .dict([
            "$version": .int(100000),
            "$archiver": .string("RTIKeyedArchiver"),
            "$top": .dict(["textOperations": .uid(1)]),
            "$objects": .array([
                .string("$null"),
                .dict([
                    "$class": .uid(8),
                    "targetSessionUUID": .uid(6),
                    "keyboardOutput": .uid(2),
                    "textToAssert": .uid(4),
                ]),
                .dict([
                    "insertionText": .uid(3),
                    "$class": .uid(5),
                ]),
                .string(text),
                .string(""),
                .dict([
                    "$classname": .string("TIKeyboardOutput"),
                    "$classes": .array([.string("TIKeyboardOutput"), .string("NSObject")]),
                ]),
                .dict([
                    "NS.uuidbytes": .data(sessionUUID),
                    "$class": .uid(7),
                ]),
                .dict([
                    "$classname": .string("NSUUID"),
                    "$classes": .array([.string("NSUUID"), .string("NSObject")]),
                ]),
                .dict([
                    "$classname": .string("RTITextOperations"),
                    "$classes": .array([.string("RTITextOperations"), .string("NSObject")]),
                ]),
            ]),
        ])
        return b.write(root)
    }

    private enum BPValue {
        case int(Int64)
        case uid(UInt8)
        case string(String)
        case data(Data)
        case array([BPValue])
        case dict([(String, BPValue)])

        static func dict(_ pairs: KeyValuePairs<String, BPValue>) -> BPValue {
            .dict(Array(pairs))
        }
    }

    /// Minimal bplist00 writer supporting CFKeyedArchiverUID (0x80) tags.
    private struct BinaryPlistWriter {
        private var objects: [BPValue] = []

        mutating func write(_ root: BPValue) -> Data {
            objects.removeAll()
            let rootIdx = flatten(root)
            var out = Data("bplist00".utf8)
            var offsets: [UInt32] = []
            let refSize: Int = objects.count < 256 ? 1 : 2

            for obj in objects {
                offsets.append(UInt32(out.count))
                encode(obj, refSize: refSize, into: &out)
            }

            let offsetTableOffset = UInt64(out.count)
            let offsetIntSize: UInt8 = 4
            for off in offsets {
                var be = off.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }

            // 32-byte trailer
            out.append(Data(repeating: 0, count: 6))
            out.append(offsetIntSize)
            out.append(UInt8(refSize))
            var numObjectsBE = UInt64(objects.count).bigEndian
            var topObjectBE = UInt64(rootIdx).bigEndian
            var offsetTableBE = offsetTableOffset.bigEndian
            withUnsafeBytes(of: &numObjectsBE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &topObjectBE) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &offsetTableBE) { out.append(contentsOf: $0) }
            return out
        }

        private mutating func flatten(_ value: BPValue) -> Int {
            let idx = objects.count
            objects.append(value)
            switch value {
            case .array(let items):
                var indices: [Int] = []
                for item in items { indices.append(flatten(item)) }
                objects[idx] = .array(indices.map { .int(Int64($0)) }) // store ref indices
            case .dict(let pairs):
                var resolved: [(String, BPValue)] = []
                for (k, v) in pairs {
                    let kIdx = flatten(.string(k))
                    let vIdx = flatten(v)
                    resolved.append(("\(kIdx)", .int(Int64(vIdx))))
                }
                objects[idx] = .dict(resolved)
            default:
                break
            }
            return idx
        }

        private func writeCount(_ marker: UInt8, count: Int, into out: inout Data) {
            if count < 15 {
                out.append(marker | UInt8(count))
            } else {
                out.append(marker | 0x0F)
                writeInt(Int64(count), into: &out)
            }
        }

        private func writeInt(_ val: Int64, into out: inout Data) {
            if val >= 0 && val <= 0xFF {
                out.append(0x10); out.append(UInt8(val))
            } else if val >= 0 && val <= 0xFFFF {
                out.append(0x11)
                var be = UInt16(val).bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            } else if val >= 0 && val <= 0xFFFF_FFFF {
                out.append(0x12)
                var be = UInt32(val).bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            } else {
                out.append(0x13)
                var be = val.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
        }

        private func writeRef(_ idx: Int, refSize: Int, into out: inout Data) {
            if refSize == 1 {
                out.append(UInt8(idx))
            } else {
                var be = UInt16(idx).bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
        }

        private func encode(_ value: BPValue, refSize: Int, into out: inout Data) {
            switch value {
            case .int(let v):
                writeInt(v, into: &out)
            case .uid(let u):
                out.append(0x80)
                out.append(u)
            case .string(let s):
                if s.allSatisfy({ $0.isASCII }) {
                    let ascii = Data(s.utf8)
                    writeCount(0x50, count: ascii.count, into: &out)
                    out.append(ascii)
                } else {
                    let utf16 = Array(s.utf16)
                    writeCount(0x60, count: utf16.count, into: &out)
                    for unit in utf16 {
                        var be = unit.bigEndian
                        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
                    }
                }
            case .data(let d):
                writeCount(0x40, count: d.count, into: &out)
                out.append(d)
            case .array(let refItems):
                writeCount(0xA0, count: refItems.count, into: &out)
                for item in refItems {
                    if case .int(let ref) = item { writeRef(Int(ref), refSize: refSize, into: &out) }
                }
            case .dict(let pairs):
                writeCount(0xD0, count: pairs.count, into: &out)
                for (kStr, _) in pairs {
                    writeRef(Int(kStr) ?? 0, refSize: refSize, into: &out)
                }
                for (_, vRef) in pairs {
                    if case .int(let ref) = vRef { writeRef(Int(ref), refSize: refSize, into: &out) }
                }
            }
        }
    }
}
