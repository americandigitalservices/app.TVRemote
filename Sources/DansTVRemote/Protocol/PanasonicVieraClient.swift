import Foundation
import CryptoKit
import CommonCrypto

// MARK: - Panasonic VIERA Errors & Models (UPnP SOAP :55000 Classic & 2018+ Encrypted)

enum PanasonicVieraError: LocalizedError {
    case invalidURL
    case pairingFailed(String)
    case cryptoError(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Panasonic VIERA address"
        case .pairingFailed(let msg): return "Panasonic VIERA pairing failed: \(msg)"
        case .cryptoError(let msg): return "Panasonic VIERA crypto error: \(msg)"
        case .requestFailed(let msg): return "Panasonic VIERA error: \(msg)"
        }
    }
}

struct PanasonicDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let port: UInt16
    let requiresEncryption: Bool
    let macAddress: String?
}

// MARK: - Panasonic VIERA 2018+ AES-128-CBC / HMAC-SHA256 Crypto (Testable)

enum PanasonicVieraCrypto {
    /// Publicly documented 32-byte Panasonic VIERA HMAC key derivation mask.
    static let hmacKeyMaskHex = "15C95AC2B08AA7EB4E228F811E34D04FA54BA7DCAC9879FA8ACDA3FC244F3854"

    struct SessionKeys: Equatable {
        let iv: Data       // 16 bytes
        let aesKey: Data   // 16 bytes
        let hmacKey: Data  // 32 bytes
    }

    /// Derives the 16-byte AES-128-CBC key and 32-byte HMAC-SHA256 key from a 16-byte challenge/encryption key (`iv`).
    static func deriveSessionKeys(fromKeyData iv: Data) -> SessionKeys? {
        guard iv.count == 16,
              let mask = SamsungSmartCrypto.hexToData(hmacKeyMaskHex),
              mask.count == 32 else {
            return nil
        }

        // Byte-reversed bitwise NOT per 4-byte word
        var aesKey = Data(count: 16)
        for i in stride(from: 0, to: 16, by: 4) {
            aesKey[i]     = ~iv[i + 3]
            aesKey[i + 1] = ~iv[i + 2]
            aesKey[i + 2] = ~iv[i + 1]
            aesKey[i + 3] = ~iv[i]
        }

        // 32-byte HMAC key = (iv || iv) XOR hmacKeyMask
        var hmacKey = Data(count: 32)
        for i in 0..<32 {
            hmacKey[i] = iv[i % 16] ^ mask[i]
        }

        return SessionKeys(iv: iv, aesKey: aesKey, hmacKey: hmacKey)
    }

    /// Encrypts a plaintext SOAP XML fragment using Panasonic's 16-byte header + AES-128-CBC + HMAC-SHA256 envelope.
    static func encryptPayload(
        _ plaintext: String,
        keys: SessionKeys,
        randomPrefix: Data? = nil
    ) -> String? {
        let plainData = Data(plaintext.utf8)
        let prefix: Data
        if let r = randomPrefix, r.count == 12 {
            prefix = r
        } else {
            prefix = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        }

        // 16-byte header: 12 random bytes + 4-byte big-endian plaintext length
        var lenBE = UInt32(plainData.count).bigEndian
        let lenBytes = Data(bytes: &lenBE, count: 4)
        let body = prefix + lenBytes + plainData

        guard let ciphertext = SamsungSmartCrypto.aesCrypt(
            operation: CCOperation(kCCEncrypt),
            options: CCOptions(kCCOptionPKCS7Padding),
            key: keys.aesKey,
            iv: keys.iv,
            input: body
        ) else {
            return nil
        }

        let sig = Data(HMAC<SHA256>.authenticationCode(for: ciphertext, using: SymmetricKey(data: keys.hmacKey)))
        return (ciphertext + sig).base64EncodedString()
    }

    /// Decrypts a base64-encoded Panasonic VIERA encrypted SOAP response.
    static func decryptPayload(_ base64: String, keys: SessionKeys) -> String? {
        guard let raw = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
              raw.count > 32 else {
            return nil
        }
        let ciphertext = raw.prefix(raw.count - 32)
        guard let decrypted = SamsungSmartCrypto.aesCrypt(
            operation: CCOperation(kCCDecrypt),
            options: CCOptions(kCCOptionPKCS7Padding),
            key: keys.aesKey,
            iv: keys.iv,
            input: Data(ciphertext)
        ), decrypted.count >= 16 else {
            return nil
        }
        let payloadLen = (Int(decrypted[12]) << 24)
            | (Int(decrypted[13]) << 16)
            | (Int(decrypted[14]) << 8)
            | Int(decrypted[15])
        let end = min(decrypted.count, 16 + max(0, payloadLen))
        return String(decoding: decrypted[16..<end], as: UTF8.self)
    }
}

// MARK: - Panasonic VIERA Client (UPnP SOAP :55000)

actor PanasonicVieraClient {
    let host: String
    let port: UInt16

    private static let nrcURN = "urn:panasonic-com:service:p00NetworkControl:1"

    private let session: URLSession
    private var appId: String?
    private var encKeyBase64: String?
    private var sessionKeys: PanasonicVieraCrypto.SessionKeys?
    private var sessionId: String?
    private var sessionSeqNum: Int = 1
    private var pendingChallengeKeys: PanasonicVieraCrypto.SessionKeys?

    init(host: String, port: UInt16 = 55000) {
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

    static func probeDeviceInfo(host: String, port: UInt16 = 55000, timeoutSeconds: TimeInterval = 1.5) async -> PanasonicDeviceInfo? {
        guard let url = URL(string: "http://\(host):\(port)/nrc/ddd.xml") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        guard let (data, resp) = try? await probeSession.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        let xml = String(decoding: data, as: UTF8.self)
        guard let parsed = parseDDDXML(xml, host: host, port: port) else { return nil }

        // Check whether this VIERA requires 2018+ encrypted pairing (e.g. FZ/GZ/HZ/JZ/LZ/MZ series)
        let needsEnc = await probeRequiresEncryption(host: host, port: port, session: probeSession)
        return PanasonicDeviceInfo(
            id: parsed.id,
            name: parsed.name,
            model: parsed.model,
            os: needsEnc ? "My Home Screen (PIN)" : "My Home Screen",
            port: port,
            requiresEncryption: needsEnc,
            macAddress: nil
        )
    }

    static func parseDDDXML(_ xml: String, host: String, port: UInt16 = 55000) -> PanasonicDeviceInfo? {
        let isPanasonic = xml.localizedCaseInsensitiveContains("Panasonic")
            || xml.localizedCaseInsensitiveContains("p00NetworkControl")
            || xml.localizedCaseInsensitiveContains("VIERA")
        guard isPanasonic else { return nil }
        let name = extractXMLTag("friendlyName", from: xml) ?? "Panasonic VIERA"
        let model = extractXMLTag("modelName", from: xml) ?? "Panasonic VIERA"
        let udn = extractXMLTag("UDN", from: xml) ?? "panasonic-\(host)"
        return PanasonicDeviceInfo(
            id: udn,
            name: name,
            model: model,
            os: "My Home Screen",
            port: port,
            requiresEncryption: false,
            macAddress: nil
        )
    }

    private static func probeRequiresEncryption(host: String, port: UInt16, session: URLSession) async -> Bool {
        guard let url = URL(string: "http://\(host):\(port)/nrc/control_0") else { return false }
        let body = buildSOAPEnvelope(action: "X_GetEncryptSessionId", innerXML: "<X_ApplicationId></X_ApplicationId>")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(nrcURN)#X_GetEncryptSessionId\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(body.utf8)
        if let (data, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse {
            let text = String(decoding: data, as: UTF8.self)
            // Classic TVs return UPnP Invalid Action (401); 2018+ encrypted TVs return 200 or auth error (600/800)
            if http.statusCode == 200 || text.contains("X_SessionId") || text.contains("<errorCode>600</errorCode>") {
                return true
            }
        }
        return false
    }

    // MARK: - Key Mapping & SOAP Builders (Testable)

    static func mapCommandToKey(_ command: String) -> String? {
        switch command {
        case "up": return "NRC_UP-ONOFF"
        case "down": return "NRC_DOWN-ONOFF"
        case "left": return "NRC_LEFT-ONOFF"
        case "right": return "NRC_RIGHT-ONOFF"
        case "select": return "NRC_ENTER-ONOFF"
        case "menu": return "NRC_RETURN-ONOFF"
        case "home": return "NRC_HOME-ONOFF"
        case "home_hold", "settings_menu": return "NRC_MENU-ONOFF"
        case "exit": return "NRC_CANCEL-ONOFF"
        case "volume_up": return "NRC_VOLUP-ONOFF"
        case "volume_down": return "NRC_VOLDOWN-ONOFF"
        case "mute": return "NRC_MUTE-ONOFF"
        case "turn_off", "turn_on": return "NRC_POWER-ONOFF"
        case "play", "play_pause": return "NRC_PLAY-ONOFF"
        case "pause": return "NRC_PAUSE-ONOFF"
        case "stop": return "NRC_STOP-ONOFF"
        case "skip_backward": return "NRC_REW-ONOFF"
        case "skip_forward": return "NRC_FF-ONOFF"
        case "channel_up": return "NRC_CH_UP-ONOFF"
        case "channel_down": return "NRC_CH_DOWN-ONOFF"
        case "channel_prev": return "NRC_R_TUNE-ONOFF"
        case "input_source": return "NRC_CHG_INPUT-ONOFF"
        case "guide": return "NRC_EPG-ONOFF"
        case "info": return "NRC_INFO-ONOFF"
        case "captions": return "NRC_STTL-ONOFF"
        case "color_red": return "NRC_RED-ONOFF"
        case "color_green": return "NRC_GREEN-ONOFF"
        case "color_yellow": return "NRC_YELLOW-ONOFF"
        case "color_blue": return "NRC_BLUE-ONOFF"
        case "num_0": return "NRC_D0-ONOFF"
        case "num_1": return "NRC_D1-ONOFF"
        case "num_2": return "NRC_D2-ONOFF"
        case "num_3": return "NRC_D3-ONOFF"
        case "num_4": return "NRC_D4-ONOFF"
        case "num_5": return "NRC_D5-ONOFF"
        case "num_6": return "NRC_D6-ONOFF"
        case "num_7": return "NRC_D7-ONOFF"
        case "num_8": return "NRC_D8-ONOFF"
        case "num_9": return "NRC_D9-ONOFF"
        default: return nil
        }
    }

    static func buildSOAPEnvelope(action: String, innerXML: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:\(action) xmlns:u="\(nrcURN)">
              \(innerXML)
            </u:\(action)>
          </s:Body>
        </s:Envelope>
        """
    }

    // MARK: - Auth, Pairing & Control

    func configureEncryption(appId: String?, encKeyBase64: String?) {
        self.appId = appId
        self.encKeyBase64 = encKeyBase64
        if let encKeyBase64, let raw = Data(base64Encoded: encKeyBase64) {
            self.sessionKeys = PanasonicVieraCrypto.deriveSessionKeys(fromKeyData: raw)
        } else {
            self.sessionKeys = nil
        }
        self.sessionId = nil
        self.sessionSeqNum = 1
    }

    /// Triggers the 4-digit PIN display on 2018+ encrypted Panasonic VIERA TVs.
    func startPairing() async throws {
        let resp = try await postSOAP(
            action: "X_DisplayPinCode",
            innerXML: "<X_DeviceName>Dan's TV Remote</X_DeviceName>"
        )
        guard let challengeB64 = Self.extractXMLTag("X_ChallengeKey", from: resp),
              let challengeData = Data(base64Encoded: challengeB64),
              let keys = PanasonicVieraCrypto.deriveSessionKeys(fromKeyData: challengeData) else {
            throw PanasonicVieraError.pairingFailed("TV did not return encryption challenge key")
        }
        self.pendingChallengeKeys = keys
    }

    /// Authorizes the 4-digit PIN and returns `(appId, encKeyBase64)` for persistence.
    func finishPairing(pin: String) async throws -> (appId: String, encKeyBase64: String) {
        guard let keys = pendingChallengeKeys else {
            throw PanasonicVieraError.pairingFailed("Pairing session expired — please retry")
        }
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let encryptedAuthInfo = PanasonicVieraCrypto.encryptPayload("<X_PinCode>\(cleanPin)</X_PinCode>", keys: keys) else {
            throw PanasonicVieraError.cryptoError("Failed to encrypt PIN payload")
        }
        let resp = try await postSOAP(
            action: "X_RequestAuth",
            innerXML: "<X_AuthInfo>\(encryptedAuthInfo)</X_AuthInfo>"
        )
        guard let authResultB64 = Self.extractXMLTag("X_AuthResult", from: resp),
              let decrypted = PanasonicVieraCrypto.decryptPayload(authResultB64, keys: keys),
              let newAppId = Self.extractXMLTag("X_AppId", from: decrypted),
              let newEncKey = Self.extractXMLTag("X_EncKey", from: decrypted) else {
            throw PanasonicVieraError.pairingFailed("PIN rejected or invalid auth response")
        }
        configureEncryption(appId: newAppId, encKeyBase64: newEncKey)
        pendingChallengeKeys = nil
        AppLog.panasonic.info("Paired encrypted Panasonic VIERA TV at \(self.host):\(self.port)")
        return (newAppId, newEncKey)
    }

    func sendCommand(_ command: String) async throws {
        guard let key = Self.mapCommandToKey(command) else { return }
        if let appId, let keys = sessionKeys {
            try await sendEncryptedKey(key, appId: appId, keys: keys)
        } else {
            _ = try await postSOAP(action: "X_SendKey", innerXML: "<X_KeyEvent>\(key)</X_KeyEvent>")
        }
    }

    private func sendEncryptedKey(_ key: String, appId: String, keys: PanasonicVieraCrypto.SessionKeys) async throws {
        if sessionId == nil {
            try await refreshEncryptedSession(appId: appId, keys: keys)
        }
        guard let sid = sessionId else {
            throw PanasonicVieraError.requestFailed("Could not open encrypted session")
        }
        let seq = sessionSeqNum
        sessionSeqNum += 1
        let inner = """
        <X_OriginalCommand>
          <u:X_SendKey xmlns:u="\(Self.nrcURN)">
            <X_KeyEvent>\(key)</X_KeyEvent>
          </u:X_SendKey>
        </X_OriginalCommand>
        <X_SessionId>\(sid)</X_SessionId>
        <X_SessionSeqNum>\(seq)</X_SessionSeqNum>
        """
        guard let encCmd = PanasonicVieraCrypto.encryptPayload(inner, keys: keys) else {
            throw PanasonicVieraError.cryptoError("Failed to encrypt command")
        }
        do {
            _ = try await postSOAP(
                action: "X_EncryptedCommand",
                innerXML: "<X_ApplicationId>\(appId)</X_ApplicationId><X_EncInfo>\(encCmd)</X_EncInfo>"
            )
        } catch {
            // Re-establish encrypted session once if the TV rotated/timed out the session
            self.sessionId = nil
            try await refreshEncryptedSession(appId: appId, keys: keys)
            guard let freshSid = self.sessionId else { throw error }
            let retrySeq = sessionSeqNum
            sessionSeqNum += 1
            let retryInner = """
            <X_OriginalCommand>
              <u:X_SendKey xmlns:u="\(Self.nrcURN)">
                <X_KeyEvent>\(key)</X_KeyEvent>
              </u:X_SendKey>
            </X_OriginalCommand>
            <X_SessionId>\(freshSid)</X_SessionId>
            <X_SessionSeqNum>\(retrySeq)</X_SessionSeqNum>
            """
            guard let retryEnc = PanasonicVieraCrypto.encryptPayload(retryInner, keys: keys) else { throw error }
            _ = try await postSOAP(
                action: "X_EncryptedCommand",
                innerXML: "<X_ApplicationId>\(appId)</X_ApplicationId><X_EncInfo>\(retryEnc)</X_EncInfo>"
            )
        }
    }

    private func refreshEncryptedSession(appId: String, keys: PanasonicVieraCrypto.SessionKeys) async throws {
        guard let encAppId = PanasonicVieraCrypto.encryptPayload("<X_ApplicationId>\(appId)</X_ApplicationId>", keys: keys) else {
            throw PanasonicVieraError.cryptoError("Failed to encrypt session request")
        }
        let resp = try await postSOAP(
            action: "X_GetEncryptSessionId",
            innerXML: "<X_ApplicationId>\(appId)</X_ApplicationId><X_EncInfo>\(encAppId)</X_EncInfo>"
        )
        if let encResult = Self.extractXMLTag("X_EncResult", from: resp),
           let dec = PanasonicVieraCrypto.decryptPayload(encResult, keys: keys),
           let sid = Self.extractXMLTag("X_SessionId", from: dec) {
            self.sessionId = sid
            self.sessionSeqNum = 1
            return
        }
        if let sid = Self.extractXMLTag("X_SessionId", from: resp) {
            self.sessionId = sid
            self.sessionSeqNum = 1
            return
        }
        throw PanasonicVieraError.requestFailed("TV did not return encrypted session ID")
    }

    private func postSOAP(action: String, innerXML: String) async throws -> String {
        guard let url = URL(string: "http://\(host):\(port)/nrc/control_0") else {
            throw PanasonicVieraError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(Self.nrcURN)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(Self.buildSOAPEnvelope(action: action, innerXML: innerXML).utf8)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw PanasonicVieraError.requestFailed("HTTP \(status)")
        }
        return String(decoding: data, as: UTF8.self)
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
