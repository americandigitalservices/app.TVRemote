import Foundation
import CryptoKit
import CommonCrypto

// MARK: - Samsung 2014–2015 H/J-Series Encrypted SmartView Crypto (SPC)

/// Pure-Swift implementation of the Samsung SmartView2 Secure Pairing Protocol (SPC)
/// and AES-128-ECB command encryption used by 2014–2015 Samsung H and J series TVs
/// (e.g. UN50H6350, Orsay / early Tizen with `:8080/ws/pairing` and `:8000/socket.io/1/`).
enum SamsungSmartCrypto {
    // Publicly documented Samsung SmartView2 H/J-series pairing parameters
    static let publicKeyHex = "2cb12bb2cbf7cec713c0fff7b59ae68a96784ae517f41d259a45d20556177c0ffe951ca60ec03a990c9412619d1bee30adc7773088c5721664cffcedacf6d251cb4b76e2fd7aef09b3ae9f9496ac8d94ed2b262eee37291c8b237e880cc7c021fb1be0881f3d0bffa4234d3b8e6a61530c00473ce169c025f47fcc001d9b8051"
    static let privateKeyHex = "2fd6334713816fae018cdee4656c5033a8d6b00e8eaea07b3624999242e96247112dcd019c4191f4643c3ce1605002b2e506e7f1d1ef8d9b8044e46d37c0d5263216a87cd783aa185490436c4a0cb2c524e15bc1bfeae703bcbc4b74a0540202e8d79cadaae85c6f9c218bc1107d1f5b4b9bd87160e782f4e436eeb17485ab4d"
    static let wbKeyHex = "abbb120c09e7114243d1fa0102163b27"
    static let transKeyHex = "6c9474469ddf7578f3e5ad8a4c703d99"
    static let primeHex = "b361eb0ab01c3439f2c16ffda7b05e3e320701ebee3e249123c3586765fd5bf6c1dfa88bb6bb5da3fde74737cd88b6a26c5ca31d81d18e3515533d08df619317063224cf0943a2f29a5fe60c1c31ddf28334ed76a6478a1122fb24c4a94c8711617ddfe90cf02e643cd82d4748d6d4a7ca2f47d88563aa2baf6482e124acd7dd"

    struct ServerHelloResult {
        let serverHello: Data
        let dataHash: Data
        let aesKey: Data
    }

    struct ClientHelloResult {
        let ctx: Data      // 16-byte AES-128-ECB session key for commands
        let skPrime: Data  // 20-byte SHA-1 session secret for Ack messages
    }

    static func sha1(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }

    static func hexToData(_ hex: String) -> Data? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0 else { return nil }
        var out = Data()
        out.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    static func dataToHexUpper(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    static func aesCrypt(
        operation: CCOperation,
        options: CCOptions,
        key: Data,
        iv: Data? = nil,
        input: Data
    ) -> Data? {
        let outCapacity = input.count + kCCBlockSizeAES128
        var outBuf = Data(count: outCapacity)
        var outLen: size_t = 0
        let status: CCCryptorStatus = outBuf.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    if let iv {
                        return iv.withUnsafeBytes { ivPtr in
                            CCCrypt(
                                operation,
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyPtr.baseAddress, key.count,
                                ivPtr.baseAddress,
                                inPtr.baseAddress, input.count,
                                outPtr.baseAddress, outCapacity,
                                &outLen
                            )
                        }
                    } else {
                        return CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyPtr.baseAddress, key.count,
                            nil,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, outCapacity,
                            &outLen
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        outBuf.count = outLen
        return outBuf
    }

    /// Encrypts 128-byte buffer block-by-block with `wbKey` using zero IV (equivalent to AES-128-ECB no-padding).
    static func encryptParameterData(_ input: Data) -> Data? {
        guard input.count == 128, let wbKey = hexToData(wbKeyHex) else { return nil }
        return aesCrypt(operation: CCOperation(kCCEncrypt), options: CCOptions(kCCOptionECBMode), key: wbKey, input: input)
    }

    /// Decrypts 128-byte buffer block-by-block with `wbKey` using zero IV (equivalent to AES-128-ECB no-padding).
    static func decryptParameterData(_ input: Data) -> Data? {
        guard input.count == 128, let wbKey = hexToData(wbKeyHex) else { return nil }
        return aesCrypt(operation: CCOperation(kCCDecrypt), options: CCOptions(kCCOptionECBMode), key: wbKey, input: input)
    }

    /// Single-block AES-128-ECB transform with `transKey` (SamyGO / SmartView2 key derivation).
    static func applyKeyTransform(_ input16: Data) -> Data? {
        guard input16.count == 16, let transKey = hexToData(transKeyHex) else { return nil }
        return aesCrypt(operation: CCOperation(kCCEncrypt), options: CCOptions(kCCOptionECBMode), key: transKey, input: input16)
    }

    static func generateServerHello(userId: String, pin: String) -> ServerHelloResult? {
        guard let pubKey = hexToData(publicKeyHex), pubKey.count == 128 else { return nil }
        let pinHash = sha1(Data(pin.utf8))
        let aesKey = Data(pinHash.prefix(16))
        let zeroIV = Data(repeating: 0, count: 16)

        guard let encrypted = aesCrypt(
            operation: CCOperation(kCCEncrypt),
            options: 0, // CBC, no padding (pubKey is exact 128 bytes)
            key: aesKey,
            iv: zeroIV,
            input: pubKey
        ), encrypted.count == 128 else {
            return nil
        }

        guard let swapped = encryptParameterData(encrypted), swapped.count == 128 else {
            return nil
        }

        let userBytes = Data(userId.utf8)
        var data = Data()
        var userLenBE = UInt32(userBytes.count).bigEndian
        data.append(Data(bytes: &userLenBE, count: 4))
        data.append(userBytes)
        data.append(swapped)

        let dataHash = sha1(data)

        var serverHello = Data([0x01, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00])
        var payloadLenBE = UInt32(userBytes.count + 132).bigEndian
        serverHello.append(Data(bytes: &payloadLenBE, count: 4))
        serverHello.append(data)
        serverHello.append(Data(repeating: 0, count: 5))

        return ServerHelloResult(serverHello: serverHello, dataHash: dataHash, aesKey: aesKey)
    }

    static func parseClientHello(
        clientHelloHex: String,
        dataHash: Data,
        aesKey: Data,
        gUserId: String
    ) -> ClientHelloResult? {
        guard let data = hexToData(clientHelloHex), data.count >= 15 + 128 + 20 + 5 else {
            return nil
        }
        guard let pubKeyBytes = hexToData(publicKeyHex),
              let primeBytes = hexToData(primeHex),
              let privBytes = hexToData(privateKeyHex) else {
            return nil
        }

        let userIdLenPos = 11
        let userIdPos = 15
        let gxSize = 128
        let shaLen = 20

        let userIdLen = Int(
            (UInt32(data[userIdLenPos]) << 24) |
            (UInt32(data[userIdLenPos + 1]) << 16) |
            (UInt32(data[userIdLenPos + 2]) << 8) |
            UInt32(data[userIdLenPos + 3])
        )
        let flagPos = userIdPos + userIdLen + gxSize + shaLen
        guard userIdLen >= 0, flagPos + 5 <= data.count else { return nil }

        let userId = data[userIdPos..<(userIdPos + userIdLen)]
        let pEncWBGx = Data(data[(userIdPos + userIdLen)..<(userIdPos + userIdLen + gxSize)])
        let dataHash2 = Data(data[(userIdPos + userIdLen + gxSize)..<flagPos])

        guard let pEncGx = decryptParameterData(pEncWBGx), pEncGx.count == gxSize else { return nil }
        let zeroIV = Data(repeating: 0, count: 16)
        guard let pGx = aesCrypt(
            operation: CCOperation(kCCDecrypt),
            options: 0, // CBC, no padding
            key: aesKey,
            iv: zeroIV,
            input: pEncGx
        ), pGx.count == gxSize else {
            return nil
        }

        let bnPGx = BigUInt(bigEndianData: pGx)
        let bnPriv = BigUInt(bigEndianData: privBytes)
        let bnPrime = BigUInt(bigEndianData: primeBytes)
        let secretBig = bnPGx.modPow(exponent: bnPriv, modulus: bnPrime)
        let secret = secretBig.toBigEndianData()

        var secret2 = Data(userId)
        secret2.append(secret)
        let dataHash3 = sha1(secret2)
        guard dataHash2 == dataHash3 else {
            return nil // PIN mismatch
        }

        // Verify trailing status flags are zero
        guard data[flagPos] == 0 else { return nil }
        let secondFlag =
            (UInt32(data[flagPos + 1]) << 24) |
            (UInt32(data[flagPos + 2]) << 16) |
            (UInt32(data[flagPos + 3]) << 8) |
            UInt32(data[flagPos + 4])
        guard secondFlag == 0 else { return nil }

        var finalBuffer = Data(userId)
        finalBuffer.append(Data(gUserId.utf8))
        finalBuffer.append(pGx)
        finalBuffer.append(pubKeyBytes)
        finalBuffer.append(secret)

        let skPrime = sha1(finalBuffer)
        var skZero = skPrime
        skZero.append(0x00)
        let skPrimeHash = sha1(skZero)
        guard let ctx = applyKeyTransform(Data(skPrimeHash.prefix(16))) else { return nil }

        return ClientHelloResult(ctx: ctx, skPrime: skPrime)
    }

    static func generateServerAcknowledge(skPrime: Data) -> String {
        var input = skPrime
        input.append(0x01)
        let digest = sha1(input)
        return "0103000000000000000014" + dataToHexUpper(digest) + "0000000000"
    }

    static func verifyClientAcknowledge(_ clientAckHex: String, skPrime: Data) -> Bool {
        var input = skPrime
        input.append(0x02)
        let digest = sha1(input)
        let expected = "0104000000000000000014" + dataToHexUpper(digest) + "0000000000"
        return clientAckHex.uppercased() == expected
    }

    /// Builds the Socket.IO v1 `callCommon` encrypted remote key frame for port `:8000`.
    static func buildEncryptedCommandFrame(keyCommand: String, sessionId: Int, ctxKey: Data) -> String? {
        let innerJSON = "{\"method\":\"POST\",\"body\":{\"plugin\":\"RemoteControl\",\"param1\":\"uuid:12345\",\"param2\":\"Click\",\"param3\":\"\(keyCommand)\",\"param4\":false,\"api\":\"SendRemoteKey\",\"version\":\"1.000\"}}"
        guard let encrypted = aesCrypt(
            operation: CCOperation(kCCEncrypt),
            options: CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key: ctxKey,
            input: Data(innerJSON.utf8)
        ) else {
            return nil
        }
        let intArray = encrypted.map { String($0) }.joined(separator: ",")
        return "5::/com.samsung.companion:{\"name\":\"callCommon\",\"args\":[{\"Session_Id\":\(sessionId),\"body\":\"[\(intArray)]\"}]}"
    }
}

// MARK: - Samsung 2014–2015 H/J-Series Client

actor SamsungEncryptedClient {
    let host: String
    let pairingPort: UInt16
    let socketIOPort: UInt16

    private static let userId = "654321"
    private static let appId = "12345"
    private static let deviceId = "7e509404-9d7c-46b4-8f6a-e2a9668ad184"

    private var urlSession: URLSession?
    private var webSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var onDisconnectHandler: (@Sendable () -> Void)?
    private var intentionalDisconnect = false

    private(set) var isConnected = false
    private(set) var sessionId: Int?
    private(set) var ctxKey: Data?

    init(host: String, pairingPort: UInt16 = 8080, socketIOPort: UInt16 = 8000) {
        self.host = host
        self.pairingPort = pairingPort
        self.socketIOPort = socketIOPort
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    /// Probes whether `:8000/socket.io/1/` is live (signature of 2014–2015 Samsung H/J-series encrypted TVs).
    static func probeLegacySocketIO(host: String, port: UInt16 = 8000, timeoutSeconds: TimeInterval = 1.2) async -> Bool {
        guard let url = URL(string: "http://\(host):\(port)/socket.io/1/") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let sess = URLSession(configuration: config)
        defer { sess.invalidateAndCancel() }
        do {
            let (data, resp) = try await sess.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return false }
            let text = String(decoding: data, as: UTF8.self)
            return text.contains("websocket")
        } catch {
            return false
        }
    }

    /// Encodes `sessionId` and `ctxKey` into a single string stored in `StoredDeviceCredentials.samsungToken`.
    static func encodeStoredCredential(sessionId: Int, ctxKey: Data) -> String {
        "hj:\(sessionId):\(SamsungSmartCrypto.dataToHexUpper(ctxKey))"
    }

    /// Decodes a stored `"hj:<sessionId>:<ctxHex>"` credential string.
    static func decodeStoredCredential(_ stored: String) -> (sessionId: Int, ctxKey: Data)? {
        let parts = stored.split(separator: ":")
        guard parts.count == 3, parts[0] == "hj",
              let sid = Int(parts[1]),
              let key = SamsungSmartCrypto.hexToData(String(parts[2])),
              key.count == 16 else {
            return nil
        }
        return (sid, key)
    }

    // MARK: - Pairing (:8080 CloudPINPage + /ws/pairing)

    /// Triggers the 4-digit PIN popup on the Samsung H/J-series TV screen.
    func startPairing() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5.0
        let sess = URLSession(configuration: config)
        defer { sess.invalidateAndCancel() }

        // Check if CloudPINPage is already running
        var needsShow = true
        if let checkURL = URL(string: "http://\(host):\(pairingPort)/ws/apps/CloudPINPage"),
           let (data, _) = try? await sess.data(from: checkURL) {
            let xml = String(decoding: data, as: UTF8.self)
            if xml.localizedCaseInsensitiveContains("<state>running</state>") {
                needsShow = false
            }
        }

        if needsShow {
            guard let showURL = URL(string: "http://\(host):\(pairingPort)/ws/apps/CloudPINPage") else {
                throw SamsungTVError.invalidURL
            }
            var req = URLRequest(url: showURL)
            req.httpMethod = "POST"
            req.httpBody = Data("pin4".utf8)
            _ = try await sess.data(for: req)
        }
    }

    /// Completes PIN pairing (steps 0 → 1 → 2) and returns `(sessionId, ctxKey)`.
    func finishPairing(pin: String) async throws -> (sessionId: Int, ctxKey: Data) {
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanPin.count >= 4 else {
            throw SamsungTVError.invalidResponse("Enter the 4-digit PIN displayed on your Samsung TV.")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        let sess = URLSession(configuration: config)
        defer { sess.invalidateAndCancel() }

        // Step 0: initialize pairing session
        let step0Str = "http://\(host):\(pairingPort)/ws/pairing?step=0&app_id=\(Self.appId)&device_id=\(Self.deviceId)&type=1"
        guard let step0URL = URL(string: step0Str) else { throw SamsungTVError.invalidURL }
        _ = try await sess.data(from: step0URL)

        // Step 1: ServerHello → ClientHello
        guard let hello = SamsungSmartCrypto.generateServerHello(userId: Self.userId, pin: cleanPin) else {
            throw SamsungTVError.invalidResponse("Failed to generate SmartView handshake.")
        }
        let step1Str = "http://\(host):\(pairingPort)/ws/pairing?step=1&app_id=\(Self.appId)&device_id=\(Self.deviceId)"
        guard let step1URL = URL(string: step1Str) else { throw SamsungTVError.invalidURL }
        let step1Body = "{\"auth_Data\":{\"auth_type\":\"SPC\",\"GeneratorServerHello\":\"\(SamsungSmartCrypto.dataToHexUpper(hello.serverHello))\"}}"
        var req1 = URLRequest(url: step1URL)
        req1.httpMethod = "POST"
        req1.httpBody = Data(step1Body.utf8)
        let (resp1Data, _) = try await sess.data(for: req1)
        let resp1Text = String(decoding: resp1Data, as: UTF8.self)

        guard let (requestId, clientHelloHex) = Self.parseStep1Response(resp1Text) else {
            throw SamsungTVError.invalidResponse("Unexpected pairing response from Samsung TV.")
        }
        guard let parsed = SamsungSmartCrypto.parseClientHello(
            clientHelloHex: clientHelloHex,
            dataHash: hello.dataHash,
            aesKey: hello.aesKey,
            gUserId: Self.userId
        ) else {
            throw SamsungTVError.invalidResponse("Incorrect PIN — check the 4-digit PIN on your Samsung TV.")
        }

        // Step 2: ServerAck → ClientAck + session_id
        let serverAck = SamsungSmartCrypto.generateServerAcknowledge(skPrime: parsed.skPrime)
        let step2Str = "http://\(host):\(pairingPort)/ws/pairing?step=2&app_id=\(Self.appId)&device_id=\(Self.deviceId)"
        guard let step2URL = URL(string: step2Str) else { throw SamsungTVError.invalidURL }
        let step2Body = "{\"auth_Data\":{\"auth_type\":\"SPC\",\"request_id\":\"\(requestId)\",\"ServerAckMsg\":\"\(serverAck)\"}}"
        var req2 = URLRequest(url: step2URL)
        req2.httpMethod = "POST"
        req2.httpBody = Data(step2Body.utf8)
        let (resp2Data, _) = try await sess.data(for: req2)
        let resp2Text = String(decoding: resp2Data, as: UTF8.self)

        guard let (clientAckHex, sid) = Self.parseStep2Response(resp2Text) else {
            throw SamsungTVError.invalidResponse("Failed to read session ID from Samsung TV.")
        }
        guard SamsungSmartCrypto.verifyClientAcknowledge(clientAckHex, skPrime: parsed.skPrime) else {
            throw SamsungTVError.invalidResponse("TV acknowledgement verification failed.")
        }

        await closePinPage()
        self.sessionId = sid
        self.ctxKey = parsed.ctx
        return (sid, parsed.ctx)
    }

    func closePinPage() async {
        guard let url = URL(string: "http://\(host):\(pairingPort)/ws/apps/CloudPINPage/run") else { return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        let sess = URLSession(configuration: config)
        defer { sess.invalidateAndCancel() }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await sess.data(for: req)
    }

    static func parseStep1Response(_ text: String) -> (requestId: String, clientHelloHex: String)? {
        guard let regex = try? NSRegularExpression(
            pattern: #"request_id[^0-9]*([0-9]+).*?GeneratorClientHello[^0-9a-fA-F]*([0-9a-fA-F]+)"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    static func parseStep2Response(_ text: String) -> (clientAckHex: String, sessionId: Int)? {
        guard let regex = try? NSRegularExpression(
            pattern: #"ClientAckMsg[^0-9a-fA-F]*([0-9a-fA-F]+).*?session_id[^0-9]*([0-9]+)"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3,
              let sid = Int(ns.substring(with: match.range(at: 2))) else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), sid)
    }

    // MARK: - Socket.IO v1 Remote Control Connection (:8000)

    func connect(sessionId: Int, ctxKey: Data, timeoutSeconds: TimeInterval = 8.0) async throws {
        disconnect()
        intentionalDisconnect = false
        self.sessionId = sessionId
        self.ctxKey = ctxKey

        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        guard let handshakeURL = URL(string: "http://\(host):\(socketIOPort)/socket.io/1/?t=\(millis)") else {
            throw SamsungTVError.invalidURL
        }
        let httpConfig = URLSessionConfiguration.ephemeral
        httpConfig.timeoutIntervalForRequest = timeoutSeconds
        let httpSession = URLSession(configuration: httpConfig)
        defer { httpSession.invalidateAndCancel() }

        let (hsData, hsResp) = try await httpSession.data(from: handshakeURL)
        guard let http = hsResp as? HTTPURLResponse, http.statusCode == 200 else {
            throw SamsungTVError.invalidResponse("Socket.IO handshake failed on port \(socketIOPort).")
        }
        let hsText = String(decoding: hsData, as: UTF8.self)
        guard let socketSid = hsText.split(separator: ":").first.map(String.init), !socketSid.isEmpty else {
            throw SamsungTVError.invalidResponse("Invalid Socket.IO session response.")
        }

        guard let wsURL = URL(string: "ws://\(host):\(socketIOPort)/socket.io/1/websocket/\(socketSid)") else {
            throw SamsungTVError.invalidURL
        }

        let wsConfig = URLSessionConfiguration.default
        wsConfig.timeoutIntervalForRequest = timeoutSeconds
        let sess = URLSession(configuration: wsConfig)
        let ws = sess.webSocketTask(with: wsURL)
        self.urlSession = sess
        self.webSocket = ws
        ws.resume()

        // Wait briefly for Socket.IO connect frame ("1::") then join /com.samsung.companion
        try? await Task.sleep(nanoseconds: 200_000_000)
        try await ws.send(.string("1::/com.samsung.companion"))
        try? await Task.sleep(nanoseconds: 150_000_000)

        self.isConnected = true
        AppLog.samsung.info("Connected to Samsung H/J-series TV at \(self.host, privacy: .public) (session \(sessionId))")
        startReceiveLoop(ws: ws)
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await ws.receive()
                    if case .string(let text) = msg, text.hasPrefix("2::") {
                        // Socket.IO v1 heartbeat ping -> reply pong to keep socket open
                        try? await ws.send(.string("2::"))
                    }
                } catch {
                    await self?.handleSocketClosed(reason: error.localizedDescription)
                    break
                }
            }
        }
    }

    private func handleSocketClosed(reason: String) {
        guard !intentionalDisconnect else { return }
        AppLog.samsung.warning("Samsung H/J-series Socket.IO closed: \(reason, privacy: .public)")
        isConnected = false
        onDisconnectHandler?()
    }

    func disconnect() {
        intentionalDisconnect = true
        isConnected = false
        receiveTask?.cancel()
        receiveTask = nil
        webSocket?.cancel(with: .normalClosure, reason: nil)
        webSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    // MARK: - Commands & DIAL App Launching

    static func mapCommandToKey(_ command: String) -> String? {
        if command == "turn_off" {
            return "KEY_POWEROFF"
        }
        return SamsungTVClient.mapCommandToKey(command)
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        try await sendKey(key)
    }

    func sendKey(_ key: String) async throws {
        guard let ws = webSocket, isConnected, let sid = sessionId, let ctx = ctxKey else {
            throw SamsungTVError.notConnected
        }
        guard let frame = SamsungSmartCrypto.buildEncryptedCommandFrame(keyCommand: key, sessionId: sid, ctxKey: ctx) else {
            throw SamsungTVError.invalidResponse("Failed to encrypt command \(key)")
        }
        try await ws.send(.string(frame))
    }

    static let curatedLegacyApps: [TVApp] = [
        TVApp(id: "YouTube", name: "YouTube"),
        TVApp(id: "Netflix", name: "Netflix"),
        TVApp(id: "AmazonInstantVideo", name: "Prime Video"),
        TVApp(id: "Hulu", name: "Hulu"),
        TVApp(id: "Plex", name: "Plex"),
    ]

    func launchApp(appId: String) async throws {
        let urls = [
            "http://\(host):8001/ws/apps/\(appId)",
            "http://\(host):\(pairingPort)/ws/apps/\(appId)",
        ]
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        let sess = URLSession(configuration: config)
        defer { sess.invalidateAndCancel() }
        for urlStr in urls {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            if let (_, resp) = try? await sess.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                return
            }
        }
    }
}
