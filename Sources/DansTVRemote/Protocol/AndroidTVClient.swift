import Foundation
import Network
import Security
import CryptoKit

// MARK: - Android TV / Google TV Errors & Info

enum AndroidTVError: LocalizedError {
    case certificateSetupFailed(String)
    case notConnected
    case invalidPinFormat
    case pinMismatch
    case pairingFailed(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .certificateSetupFailed(let msg): return "Android TV certificate setup failed: \(msg)"
        case .notConnected: return "Android / Google TV is not connected"
        case .invalidPinFormat: return "Enter the 6-character hex code shown on your TV (0–9, A–F)."
        case .pinMismatch: return "PIN check failed — double-check the 6-character code on your TV."
        case .pairingFailed(let msg): return "Android TV pairing failed: \(msg)"
        case .timeout: return "Timed out waiting for Android / Google TV response."
        }
    }
}

struct AndroidTVDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let remotePort: UInt16
    let adbAvailable: Bool
}

// MARK: - Minimal ASN.1 DER Builder for Pure-Swift Self-Signed X.509 Certificates (macOS + iOS)

private enum DER {
    static func length(_ len: Int) -> Data {
        if len < 0x80 {
            return Data([UInt8(len)])
        }
        var bytes: [UInt8] = []
        var remaining = len
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return Data([UInt8(0x80 | bytes.count)] + bytes)
    }

    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        var out = Data([tag])
        out.append(length(value.count))
        out.append(value)
        return out
    }

    static func sequence(_ parts: [Data]) -> Data {
        var body = Data()
        for p in parts { body.append(p) }
        return tlv(0x30, body)
    }

    static func set(_ parts: [Data]) -> Data {
        var body = Data()
        for p in parts { body.append(p) }
        return tlv(0x31, body)
    }

    static func integer(_ rawBigEndian: Data) -> Data {
        var bytes = [UInt8](rawBigEndian)
        while bytes.count > 1 && bytes[0] == 0 {
            bytes.removeFirst()
        }
        if bytes.isEmpty { bytes = [0] }
        if (bytes[0] & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return tlv(0x02, Data(bytes))
    }

    static func integer(_ value: Int) -> Data {
        var bytes: [UInt8] = []
        var v = value
        repeat {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        } while v > 0
        return integer(Data(bytes))
    }

    static func bitString(_ data: Data) -> Data {
        var body = Data([0x00]) // 0 unused bits
        body.append(data)
        return tlv(0x03, body)
    }

    static func oid(_ encodedBytes: [UInt8]) -> Data {
        tlv(0x06, Data(encodedBytes))
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func utf8String(_ s: String) -> Data {
        tlv(0x0C, Data(s.utf8))
    }

    static func utcTime(_ date: Date) -> Data {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(fmt.string(from: date).utf8))
    }

    static func explicitTag(_ tagNumber: UInt8, _ inner: Data) -> Data {
        tlv(0xA0 | tagNumber, inner)
    }
}

// MARK: - mTLS Client Identity & X.509 RSA Extractor (100% Pure Swift, Works on macOS + iOS)

final class AndroidTVIdentity {
    let secIdentity: SecIdentity?
    let clientCertDER: Data
    let clientModulus: Data
    let clientExponent: Data

    private static let keychainLabel = "com.americandigitalservices.DansTVRemote.androidtv"

    private init(secIdentity: SecIdentity?, clientCertDER: Data, modulus: Data, exponent: Data) {
        self.secIdentity = secIdentity
        self.clientCertDER = clientCertDER
        self.clientModulus = modulus
        self.clientExponent = exponent
    }

    /// Loads or creates a 2048-bit RSA self-signed X.509 client identity.
    /// - When `directory` is nil (production): stores key + cert in Keychain so macOS/iOS automatically
    ///   synthesizes a `SecIdentity` for Network.framework mTLS.
    /// - When `directory` is provided (unit tests): persists DER files with `0600` permissions without touching Keychain.
    static func loadOrCreate(directory: URL? = nil) throws -> AndroidTVIdentity {
        if let directory {
            return try loadOrCreateFileBacked(directory: directory)
        }
        return try loadOrCreateKeychainBacked()
    }

    private static func loadOrCreateKeychainBacked() throws -> AndroidTVIdentity {
        // 1. Check if our Keychain SecIdentity already exists
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: keychainLabel,
            kSecReturnRef as String: true,
        ]
        var ref: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess, let item = ref {
            let secId = item as! SecIdentity
            var certRef: SecCertificate?
            SecIdentityCopyCertificate(secId, &certRef)
            if let cert = certRef {
                let certDER = SecCertificateCopyData(cert) as Data
                if let (mod, exp) = extractRSAModulusAndExponent(fromX509CertDER: certDER) {
                    return AndroidTVIdentity(secIdentity: secId, clientCertDER: certDER, modulus: mod, exponent: exp)
                }
            }
        }

        // 2. Generate a fresh 2048-bit RSA keypair + self-signed X.509 cert in pure Swift
        let (privKey, certDER) = try generateSelfSignedRSAKeyAndCert()
        guard let certRef = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw AndroidTVError.certificateSetupFailed("Generated DER certificate was rejected by Security.framework")
        }

        // Clean any stale partial items before inserting the fresh pair
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrLabel as String: keychainLabel] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: keychainLabel] as CFDictionary)

        let addKeyStatus = SecItemAdd([
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privKey,
            kSecAttrLabel as String: keychainLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary, nil)
        guard addKeyStatus == errSecSuccess || addKeyStatus == errSecDuplicateItem else {
            throw AndroidTVError.certificateSetupFailed("Failed to store RSA key in Keychain (\(addKeyStatus))")
        }

        let addCertStatus = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certRef,
            kSecAttrLabel as String: keychainLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary, nil)
        guard addCertStatus == errSecSuccess || addCertStatus == errSecDuplicateItem else {
            throw AndroidTVError.certificateSetupFailed("Failed to store X.509 cert in Keychain (\(addCertStatus))")
        }

        var newRef: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &newRef) == errSecSuccess,
              let finalObj = newRef else {
            throw AndroidTVError.certificateSetupFailed("Keychain did not pair key and certificate into SecIdentity")
        }
        let secId = finalObj as! SecIdentity
        guard let (mod, exp) = extractRSAModulusAndExponent(fromX509CertDER: certDER) else {
            throw AndroidTVError.certificateSetupFailed("Could not extract RSA public key from client certificate")
        }
        return AndroidTVIdentity(secIdentity: secId, clientCertDER: certDER, modulus: mod, exponent: exp)
    }

    private static func loadOrCreateFileBacked(directory: URL) throws -> AndroidTVIdentity {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keyURL = directory.appendingPathComponent("androidtv_key.der")
        let certURL = directory.appendingPathComponent("androidtv_cert.der")

        let certDER: Data
        if let existingCert = try? Data(contentsOf: certURL),
           SecCertificateCreateWithData(nil, existingCert as CFData) != nil {
            certDER = existingCert
        } else {
            let (privKey, generatedCert) = try generateSelfSignedRSAKeyAndCert()
            certDER = generatedCert
            if let privDER = SecKeyCopyExternalRepresentation(privKey, nil) as Data? {
                try privDER.write(to: keyURL, options: [.atomic])
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            }
            try certDER.write(to: certURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: certURL.path)
        }

        guard let (mod, exp) = extractRSAModulusAndExponent(fromX509CertDER: certDER) else {
            throw AndroidTVError.certificateSetupFailed("Could not extract RSA public key from certificate")
        }
        return AndroidTVIdentity(secIdentity: nil, clientCertDER: certDER, modulus: mod, exponent: exp)
    }

    /// Generates a 2048-bit RSA private key and a valid self-signed X.509 v3 DER certificate in pure Swift.
    static func generateSelfSignedRSAKeyAndCert(commonName: String = "DansTVRemote") throws -> (privateKey: SecKey, certDER: Data) {
        var keyErr: Unmanaged<CFError>?
        guard let privKey = SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
        ] as CFDictionary, &keyErr),
              let pubKey = SecKeyCopyPublicKey(privKey),
              let pubPKCS1 = SecKeyCopyExternalRepresentation(pubKey, nil) as Data? else {
            throw AndroidTVError.certificateSetupFailed(keyErr?.takeRetainedValue().localizedDescription ?? "RSA key generation failed")
        }

        // OIDs
        let oidSHA256WithRSA: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B] // 1.2.840.113549.1.1.11
        let oidRSAEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01] // 1.2.840.113549.1.1.1
        let oidCommonName: [UInt8]    = [0x55, 0x04, 0x03]                                     // 2.5.4.3

        let sigAlg = DER.sequence([DER.oid(oidSHA256WithRSA), DER.null()])
        let spkiAlg = DER.sequence([DER.oid(oidRSAEncryption), DER.null()])
        let spki = DER.sequence([spkiAlg, DER.bitString(pubPKCS1)])

        let rdn = DER.set([DER.sequence([DER.oid(oidCommonName), DER.utf8String(commonName)])])
        let name = DER.sequence([rdn])

        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600)
        let validity = DER.sequence([DER.utcTime(notBefore), DER.utcTime(notAfter)])

        var serialBytes = [UInt8](repeating: 0, count: 8)
        for i in 0..<8 { serialBytes[i] = UInt8.random(in: 0...255) }
        serialBytes[0] &= 0x7F // ensure positive serial
        if serialBytes[0] == 0 { serialBytes[0] = 1 }

        let tbsCert = DER.sequence([
            DER.explicitTag(0, DER.integer(2)), // v3 (value 2)
            DER.integer(Data(serialBytes)),
            sigAlg,
            name,     // issuer
            validity,
            name,     // subject (self-signed)
            spki,
        ])

        var signErr: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsCert as CFData,
            &signErr
        ) as Data? else {
            throw AndroidTVError.certificateSetupFailed(signErr?.takeRetainedValue().localizedDescription ?? "Cert signing failed")
        }

        let fullCert = DER.sequence([tbsCert, sigAlg, DER.bitString(signature)])
        return (privKey, fullCert)
    }

    /// Extracts unsigned big-endian RSA `(modulus, exponent)` bytes from an X.509 DER certificate.
    static func extractRSAModulusAndExponent(fromX509CertDER der: Data) -> (modulus: Data, exponent: Data)? {
        guard let certRef = SecCertificateCreateWithData(nil, der as CFData),
              let pubKey = SecCertificateCopyKey(certRef),
              let pubDER = SecKeyCopyExternalRepresentation(pubKey, nil) as Data? else {
            return nil
        }
        return parsePKCS1RSAPublicKey(pubDER)
    }

    static func parsePKCS1RSAPublicKey(_ der: Data) -> (modulus: Data, exponent: Data)? {
        let bytes = [UInt8](der)
        var pos = 0

        func readLength() -> Int? {
            guard pos < bytes.count else { return nil }
            let first = bytes[pos]
            pos += 1
            if first & 0x80 == 0 { return Int(first) }
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, pos + count <= bytes.count else { return nil }
            var len = 0
            for _ in 0..<count {
                len = (len << 8) | Int(bytes[pos])
                pos += 1
            }
            return len
        }

        func readInteger() -> Data? {
            guard pos < bytes.count, bytes[pos] == 0x02 else { return nil }
            pos += 1
            guard let len = readLength(), pos + len <= bytes.count else { return nil }
            var slice = Data(bytes[pos..<(pos + len)])
            pos += len
            while slice.first == 0 && slice.count > 1 {
                slice.removeFirst()
            }
            return slice
        }

        guard pos < bytes.count, bytes[pos] == 0x30 else { return nil }
        pos += 1
        guard readLength() != nil else { return nil }
        guard let mod = readInteger(), let exp = readInteger() else { return nil }
        return (mod, exp)
    }

    /// Computes Android TV Remote v2 pairing secret `SHA256(clientMod || clientExp || serverMod || serverExp || nonce)`.
    static func computePairingSecret(
        clientModulus: Data,
        clientExponent: Data,
        serverModulus: Data,
        serverExponent: Data,
        pinHex: String
    ) throws -> Data {
        let cleaned = pinHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard cleaned.count == 6, let pinBytes = hexToData(cleaned), pinBytes.count == 3 else {
            throw AndroidTVError.invalidPinFormat
        }
        let checkByte = pinBytes[0]
        let nonce = Data(pinBytes[1..<3])

        var hasher = SHA256()
        hasher.update(data: clientModulus)
        hasher.update(data: clientExponent)
        hasher.update(data: serverModulus)
        hasher.update(data: serverExponent)
        hasher.update(data: nonce)
        let digest = Data(hasher.finalize())

        guard digest.first == checkByte else {
            throw AndroidTVError.pinMismatch
        }
        return digest
    }

    static func hexToData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }
}

// MARK: - Android TV Remote v2 Protobuf Builders (Testable)

enum AndroidTVProto {
    static func pairingRequest(clientName: String = "Dan's TV Remote") -> Data {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: 2)   // protocol_version = 2
        w.writeInt(field: 2, value: 200) // STATUS_OK
        w.writeMessage(field: 10) { req in
            req.writeString(field: 1, value: "com.americandigitalservices.DansTVRemote")
            req.writeString(field: 2, value: clientName)
        }
        return w.data
    }

    static func pairingOption() -> Data {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: 2)
        w.writeInt(field: 2, value: 200)
        w.writeMessage(field: 20) { opt in
            opt.writeMessage(field: 1) { enc in
                enc.writeInt(field: 1, value: 3) // ENCODING_TYPE_HEXADECIMAL
                enc.writeInt(field: 2, value: 6) // symbol_length = 6
            }
            opt.writeInt(field: 3, value: 1) // ROLE_TYPE_INPUT
        }
        return w.data
    }

    static func pairingConfiguration() -> Data {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: 2)
        w.writeInt(field: 2, value: 200)
        w.writeMessage(field: 30) { cfg in
            cfg.writeMessage(field: 1) { enc in
                enc.writeInt(field: 1, value: 3) // HEXADECIMAL
                enc.writeInt(field: 2, value: 6)
            }
            cfg.writeInt(field: 2, value: 1) // ROLE_TYPE_INPUT
        }
        return w.data
    }

    static func pairingSecret(_ secret: Data) -> Data {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: 2)
        w.writeInt(field: 2, value: 200)
        w.writeMessage(field: 40) { sec in
            sec.writeBytes(field: 1, value: secret)
        }
        return w.data
    }

    static func remoteConfigure() -> Data {
        var w = ProtoWriter()
        w.writeMessage(field: 1) { cfg in
            cfg.writeInt(field: 1, value: 622)
            cfg.writeMessage(field: 2) { info in
                info.writeString(field: 1, value: "Mac")
                info.writeString(field: 2, value: "Dan's TV Remote")
                info.writeInt(field: 3, value: 1)
                info.writeString(field: 4, value: "1")
                info.writeString(field: 5, value: "com.americandigitalservices.DansTVRemote")
                info.writeString(field: 6, value: "1.1.0")
            }
        }
        return w.data
    }

    static func remoteSetActive() -> Data {
        var w = ProtoWriter()
        w.writeMessage(field: 2) { act in
            act.writeInt(field: 1, value: 622)
        }
        return w.data
    }

    static func remotePingResponse(val1: Int64) -> Data {
        var w = ProtoWriter()
        w.writeMessage(field: 9) { pong in
            pong.writeInt(field: 1, value: val1)
        }
        return w.data
    }

    static func remoteKeyInject(keyCode: Int, direction: Int = 3) -> Data {
        var w = ProtoWriter()
        w.writeMessage(field: 10) { key in
            key.writeInt(field: 1, value: Int64(keyCode))
            key.writeInt(field: 2, value: Int64(direction))
        }
        return w.data
    }

    static func remoteAppLinkLaunch(_ url: String) -> Data {
        var w = ProtoWriter()
        w.writeMessage(field: 90) { req in
            req.writeString(field: 1, value: url)
        }
        return w.data
    }

    static func frame(_ payload: Data) -> Data {
        ProtoVarint.encode(payload.count) + payload
    }
}

// MARK: - TLS Stream Helper on Network.framework

private final class MutualTLSSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var serverCertDER: Data?
    private var onData: ((Data) -> Void)?
    private var onClosed: ((Error?) -> Void)?
    private var didClose = false

    init(host: String, port: UInt16, identity: SecIdentity, label: String) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw AndroidTVError.notConnected
        }
        self.queue = DispatchQueue(label: "com.danstvremote.\(label).\(UUID().uuidString)")
        let tlsOpts = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tlsOpts.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(tlsOpts.securityProtocolOptions, .TLSv12)

        let captureQueue = self.queue
        let box = CertBox()
        let isLocalLAN = LocalLANTrustDelegate.isPrivateLANHost(host)
        sec_protocol_options_set_verify_block(
            tlsOpts.securityProtocolOptions,
            { _, trust, completion in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                if let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                   let leaf = chain.first {
                    box.set(SecCertificateCopyData(leaf) as Data)
                }
                // Only accept self-signed TV certificates on local private RFC1918 / .local networks.
                completion(isLocalLAN)
            },
            captureQueue
        )
        let params = NWParameters(tls: tlsOpts)
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.certBox = box
    }

    private let certBox: CertBox

    private final class CertBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func set(_ d: Data) { lock.withLock { data = d } }
        func get() -> Data? { lock.withLock { data } }
    }

    var capturedServerCertDER: Data? { certBox.get() }

    func setHandlers(onData: @escaping (Data) -> Void, onClosed: @escaping (Error?) -> Void) {
        lock.withLock {
            self.onData = onData
            self.onClosed = onClosed
        }
    }

    func connect(timeoutSeconds: TimeInterval = 5.0) async throws {
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func tryAcquire() -> Bool {
                lock.withLock {
                    guard !done else { return false }
                    done = true
                    return true
                }
            }
        }
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.tryAcquire() {
                        self?.startReceiving()
                        cont.resume()
                    }
                case .failed(let err):
                    if once.tryAcquire() {
                        cont.resume(throwing: err)
                    } else {
                        self?.notifyClosed(err)
                    }
                case .cancelled:
                    if once.tryAcquire() {
                        cont.resume(throwing: AndroidTVError.notConnected)
                    } else {
                        self?.notifyClosed(nil)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                if once.tryAcquire() {
                    self?.connection.cancel()
                    cont.resume(throwing: AndroidTVError.timeout)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    func close() {
        connection.cancel()
    }

    private func startReceiving() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, err in
            guard let self else { return }
            if let data, !data.isEmpty {
                let cb = self.lock.withLock { self.onData }
                cb?(data)
            }
            if isComplete || err != nil {
                self.notifyClosed(err)
            } else {
                self.startReceiving()
            }
        }
    }

    private func notifyClosed(_ err: Error?) {
        let cb: ((Error?) -> Void)? = lock.withLock {
            guard !didClose else { return nil }
            didClose = true
            return onClosed
        }
        cb?(err)
    }
}

// MARK: - Android TV / Google TV Client (Remote Protocol v2 + Optional ADB)

actor AndroidTVClient {
    let host: String
    let remotePort: UInt16
    let pairingPort: UInt16

    private var identity: AndroidTVIdentity?
    private var pairingSocket: MutualTLSSocket?
    private var remoteSocket: MutualTLSSocket?
    private var adbClient: ADBClient?
    private var readBuffer = Data()
    private var frameWaiter: CheckedContinuation<Data, Error>?
    private var onDisconnectHandler: (@Sendable () -> Void)?
    private var intentionalDisconnect = false

    private(set) var isConnected = false
    private(set) var useADB = false

    init(host: String, remotePort: UInt16 = 6466, pairingPort: UInt16 = 6467) {
        self.host = host
        self.remotePort = remotePort
        self.pairingPort = pairingPort
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        self.onDisconnectHandler = handler
    }

    // MARK: - Discovery Probe

    static func probeDeviceInfo(host: String, timeoutSeconds: TimeInterval = 1.0) async -> AndroidTVDeviceInfo? {
        // Android TV Remote v2 listens on port 6466 (remote) and 6467 (pairing)
        let check = TCPConnection(host: host, port: 6466, label: "atv2-probe")
        defer { check.close() }
        guard (try? await check.connect(timeoutSeconds: timeoutSeconds)) != nil else {
            return nil
        }
        let adbOpen = await ADBClient.probePort(host: host, port: 5555, timeoutSeconds: 0.6)
        // Try reading friendly name via DIAL/Cast eureka_info on :8008 if available
        var name = "Google TV (\(host))"
        var model = "Android / Google TV"
        var deviceId = "androidtv-\(host)"
        if let url = URL(string: "http://\(host):8008/setup/eureka_info") {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 1.0
            let sess = URLSession(configuration: config)
            defer { sess.invalidateAndCancel() }
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let n = dict["name"] as? String, !n.isEmpty { name = n }
                if let ssdpUdn = dict["ssdp_udn"] as? String, !ssdpUdn.isEmpty { deviceId = ssdpUdn }
                if let m = dict["model_name"] as? String, !m.isEmpty { model = m }
            }
        }
        return AndroidTVDeviceInfo(
            id: deviceId,
            name: name,
            model: model,
            os: "Google TV",
            remotePort: 6466,
            adbAvailable: adbOpen
        )
    }

    // MARK: - Pairing (Port 6467, 6-char Hex PIN)

    func startPairing() async throws {
        await disconnect()
        let id = try await Task.detached(priority: .userInitiated) {
            try AndroidTVIdentity.loadOrCreate()
        }.value
        self.identity = id

        guard let secId = id.secIdentity else {
            throw AndroidTVError.certificateSetupFailed("Missing mTLS client identity")
        }
        let sock = try MutualTLSSocket(host: host, port: pairingPort, identity: secId, label: "atv2-pair")
        self.pairingSocket = sock
        readBuffer.removeAll()
        sock.setHandlers(
            onData: { [weak self] chunk in Task { await self?.handlePairingData(chunk) } },
            onClosed: { [weak self] _ in Task { await self?.handlePairingClosed() } }
        )
        try await sock.connect(timeoutSeconds: 6.0)

        try await sock.send(AndroidTVProto.frame(AndroidTVProto.pairingRequest()))
        _ = try await readNextFrame(timeoutSeconds: 6.0) // pairing_request_ack

        try await sock.send(AndroidTVProto.frame(AndroidTVProto.pairingOption()))
        _ = try await readNextFrame(timeoutSeconds: 6.0) // pairing_option

        try await sock.send(AndroidTVProto.frame(AndroidTVProto.pairingConfiguration()))
        _ = try await readNextFrame(timeoutSeconds: 6.0) // pairing_configuration_ack -> PIN now on TV!
    }

    func finishPairing(pin: String) async throws {
        guard let sock = pairingSocket, let id = identity else {
            throw AndroidTVError.notConnected
        }
        guard let serverDER = sock.capturedServerCertDER,
              let (serverMod, serverExp) = AndroidTVIdentity.extractRSAModulusAndExponent(fromX509CertDER: serverDER) else {
            throw AndroidTVError.pairingFailed("Could not inspect TV TLS certificate")
        }
        let secret = try AndroidTVIdentity.computePairingSecret(
            clientModulus: id.clientModulus,
            clientExponent: id.clientExponent,
            serverModulus: serverMod,
            serverExponent: serverExp,
            pinHex: pin
        )
        try await sock.send(AndroidTVProto.frame(AndroidTVProto.pairingSecret(secret)))
        let resp = try await readNextFrame(timeoutSeconds: 8.0)
        let reader = ProtoReader(data: resp)
        let status = reader.first(2)?.intValue ?? 0
        sock.close()
        pairingSocket = nil
        guard status == 200 else {
            throw AndroidTVError.pairingFailed("TV rejected pairing (status \(status))")
        }
    }

    // MARK: - Remote Session (Port 6466 or ADB :5555)

    func connectRemote() async throws {
        await disconnect()
        intentionalDisconnect = false
        useADB = false

        let id = try await Task.detached(priority: .userInitiated) {
            try AndroidTVIdentity.loadOrCreate()
        }.value
        self.identity = id

        guard let secId = id.secIdentity else {
            throw AndroidTVError.certificateSetupFailed("Missing mTLS client identity")
        }
        let sock = try MutualTLSSocket(host: host, port: remotePort, identity: secId, label: "atv2-remote")
        self.remoteSocket = sock
        readBuffer.removeAll()
        sock.setHandlers(
            onData: { [weak self] chunk in Task { await self?.handleRemoteData(chunk) } },
            onClosed: { [weak self] _ in Task { await self?.handleRemoteClosed() } }
        )
        try await sock.connect(timeoutSeconds: 6.0)

        try await sock.send(AndroidTVProto.frame(AndroidTVProto.remoteConfigure()))
        try await sock.send(AndroidTVProto.frame(AndroidTVProto.remoteSetActive()))
        self.isConnected = true
        AppLog.androidtv.info("Connected to Android/Google TV Remote v2 at \(self.host, privacy: .public)")
    }

    func connectADB() async throws {
        await disconnect()
        intentionalDisconnect = false
        let adb = ADBClient(host: host, port: 5555)
        try await adb.connect()
        self.adbClient = adb
        self.useADB = true
        self.isConnected = true
    }

    func disconnect() async {
        intentionalDisconnect = true
        isConnected = false
        pairingSocket?.close()
        pairingSocket = nil
        remoteSocket?.close()
        remoteSocket = nil
        await adbClient?.disconnect()
        adbClient = nil
        readBuffer.removeAll()
        if let waiter = frameWaiter {
            frameWaiter = nil
            waiter.resume(throwing: AndroidTVError.notConnected)
        }
    }

    // MARK: - Commands, Apps & Now Playing

    func sendCommand(_ command: String) async throws {
        guard let keycode = FireTVClient.mapCommandToADBKeycode(command) else { return }
        if useADB, let adb = adbClient {
            _ = try await adb.shell("input keyevent \(keycode)")
            return
        }
        guard let sock = remoteSocket, isConnected else {
            throw AndroidTVError.notConnected
        }
        try await sock.send(AndroidTVProto.frame(AndroidTVProto.remoteKeyInject(keyCode: keycode, direction: 3)))
    }

    func sendText(_ text: String) async throws {
        if useADB, let adb = adbClient {
            let escaped = FireTVClient.escapeForADBShellInputText(text)
            _ = try await adb.shell("input text \"\(escaped)\"")
        }
    }

    func sendBackspace() async throws {
        if useADB, let adb = adbClient {
            _ = try await adb.shell("input keyevent 67")
        } else if let sock = remoteSocket, isConnected {
            try await sock.send(AndroidTVProto.frame(AndroidTVProto.remoteKeyInject(keyCode: 67, direction: 3)))
        }
    }

    static let curatedAndroidTVApps: [TVApp] = [
        TVApp(id: "https://www.youtube.com", name: "YouTube"),
        TVApp(id: "https://www.netflix.com/title", name: "Netflix"),
        TVApp(id: "https://www.disneyplus.com", name: "Disney+"),
        TVApp(id: "https://app.primevideo.com", name: "Prime Video"),
        TVApp(id: "https://tv.apple.com", name: "Apple TV"),
        TVApp(id: "https://play.max.com", name: "Max"),
        TVApp(id: "https://www.hulu.com", name: "Hulu"),
        TVApp(id: "https://open.spotify.com", name: "Spotify"),
        TVApp(id: "https://app.plex.tv", name: "Plex"),
        TVApp(id: "https://tv.youtube.com", name: "YouTube TV"),
    ]

    func fetchApps() async -> [TVApp] {
        if useADB, let adb = adbClient,
           let out = try? await adb.shell("pm list packages -3") {
            let parsed = FireTVClient.parseInstalledPackages(out)
            if !parsed.isEmpty { return parsed }
        }
        return Self.curatedAndroidTVApps
    }

    func launchApp(id: String) async throws {
        if useADB, let adb = adbClient, !id.hasPrefix("http") {
            _ = try await adb.shell("monkey -p \(id) -c android.intent.category.LAUNCHER 1")
            return
        }
        guard let sock = remoteSocket, isConnected else {
            throw AndroidTVError.notConnected
        }
        try await sock.send(AndroidTVProto.frame(AndroidTVProto.remoteAppLinkLaunch(id)))
    }

    func fetchNowPlaying() async -> NowPlayingInfo {
        guard useADB, let adb = adbClient else {
            return NowPlayingInfo(
                connected: isConnected,
                title: nil, artist: nil, album: nil,
                mediaType: nil, deviceState: "Idle",
                position: nil, totalTime: nil,
                appName: nil, appId: nil,
                artworkBase64: nil, error: nil
            )
        }
        let mediaOut = (try? await adb.shell("dumpsys media_session")) ?? ""
        return FireTVClient.parseMediaSessionOutput(mediaOut)
    }

    // MARK: - Frame Handling

    private func handlePairingData(_ chunk: Data) {
        readBuffer.append(chunk)
        if let frame = popVarintFrame(), let waiter = frameWaiter {
            frameWaiter = nil
            waiter.resume(returning: frame)
        }
    }

    private func handlePairingClosed() {
        if let waiter = frameWaiter {
            frameWaiter = nil
            waiter.resume(throwing: AndroidTVError.notConnected)
        }
    }

    private func handleRemoteData(_ chunk: Data) {
        readBuffer.append(chunk)
        while let frame = popVarintFrame() {
            let r = ProtoReader(data: frame)
            // Respond to remote_ping_request (field 8) immediately to keep session alive
            if let pingData = r.first(8)?.dataValue {
                let pr = ProtoReader(data: pingData)
                let val1 = pr.first(1)?.intValue ?? 0
                if let sock = remoteSocket {
                    Task { try? await sock.send(AndroidTVProto.frame(AndroidTVProto.remotePingResponse(val1: val1))) }
                }
            }
        }
    }

    private func handleRemoteClosed() {
        guard !intentionalDisconnect else { return }
        isConnected = false
        onDisconnectHandler?()
    }

    private func popVarintFrame() -> Data? {
        guard let (len, rest) = ProtoVarint.decode(from: readBuffer),
              len >= 0, rest.count >= len else {
            return nil
        }
        let headerLen = readBuffer.count - rest.count
        let start = readBuffer.startIndex
        let frame = Data(readBuffer[(start + headerLen)..<(start + headerLen + len)])
        readBuffer.removeSubrange(start..<(start + headerLen + len))
        return frame
    }

    private func readNextFrame(timeoutSeconds: TimeInterval) async throws -> Data {
        if let existing = popVarintFrame() {
            return existing
        }
        return try await withCheckedThrowingContinuation { cont in
            self.frameWaiter = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.timeoutFrameWait()
            }
        }
    }

    private func timeoutFrameWait() {
        if let waiter = frameWaiter {
            frameWaiter = nil
            waiter.resume(throwing: AndroidTVError.timeout)
        }
    }
}
