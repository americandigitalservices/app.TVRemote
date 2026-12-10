import Foundation
import CryptoKit

// MARK: - TLV8

enum TLVTag: UInt8 {
    case method = 0x00
    case identifier = 0x01
    case salt = 0x02
    case publicKey = 0x03
    case proof = 0x04
    case encryptedData = 0x05
    case seqNo = 0x06
    case error = 0x07
    case backOff = 0x08
    case certificate = 0x09
    case signature = 0x0A
    case permissions = 0x0B
    case fragmentData = 0x0C
    case fragmentLast = 0x0D
    case name = 0x11
    case flags = 0x13
}

enum TLV8 {
    static func read(_ data: Data) -> [UInt8: Data] {
        var result: [UInt8: Data] = [:]
        var pos = 0
        let bytes = [UInt8](data)
        while pos + 2 <= bytes.count {
            let tag = bytes[pos]
            let len = Int(bytes[pos + 1])
            pos += 2
            let end = min(pos + len, bytes.count)
            let chunk = Data(bytes[pos..<end])
            if var existing = result[tag] {
                existing.append(chunk)
                result[tag] = existing
            } else {
                result[tag] = chunk
            }
            pos = end
        }
        return result
    }

    static func write(_ items: [(TLVTag, Data)]) -> Data {
        var out = Data()
        for (tag, value) in items {
            let bytes = [UInt8](value)
            if bytes.isEmpty {
                out.append(tag.rawValue)
                out.append(0)
                continue
            }
            var offset = 0
            while offset < bytes.count {
                let chunkSize = min(255, bytes.count - offset)
                out.append(tag.rawValue)
                out.append(UInt8(chunkSize))
                out.append(contentsOf: bytes[offset..<(offset + chunkSize)])
                offset += chunkSize
            }
        }
        return out
    }
}

// MARK: - Credentials

struct HAPCredentials: Codable, Equatable {
    let ltpk: Data      // Apple TV's Ed25519 public key (32 bytes)
    let ltsk: Data      // Our Ed25519 private key (32 bytes)
    let atvId: Data     // Apple TV's pairing identifier
    let clientId: Data  // Our pairing identifier (UUID utf8 bytes)
}

// MARK: - ChaCha20-Poly1305 Cipher

final class HAPChaCha20Cipher {
    enum NonceMode {
        case padded8Byte   // 4 zero bytes + 8-byte LE counter (AirPlay HAPSession & pair messages)
        case raw12Byte     // 12-byte LE counter (Companion frames)
    }

    private let outKey: SymmetricKey
    private let inKey: SymmetricKey
    private let mode: NonceMode
    private var outCounter: UInt64 = 0
    private var inCounter: UInt64 = 0

    init(outKey: Data, inKey: Data, mode: NonceMode = .padded8Byte) {
        self.outKey = SymmetricKey(data: outKey)
        self.inKey = SymmetricKey(data: inKey)
        self.mode = mode
    }

    private func makeNonce(counter: UInt64) throws -> ChaChaPoly.Nonce {
        var le = counter.littleEndian
        let counterBytes = withUnsafeBytes(of: &le) { Data($0) } // 8 bytes
        let nonceData: Data
        switch mode {
        case .padded8Byte:
            nonceData = Data(repeating: 0, count: 4) + counterBytes
        case .raw12Byte:
            nonceData = counterBytes + Data(repeating: 0, count: 4)
        }
        return try ChaChaPoly.Nonce(data: nonceData)
    }

    private func padExplicitNonce(_ raw: Data) throws -> ChaChaPoly.Nonce {
        if raw.count == 12 {
            return try ChaChaPoly.Nonce(data: raw)
        }
        let padded = Data(repeating: 0, count: max(0, 12 - raw.count)) + raw
        return try ChaChaPoly.Nonce(data: padded)
    }

    func encrypt(_ plaintext: Data, nonce explicitNonce: Data? = nil, aad: Data? = nil) throws -> Data {
        let nonce: ChaChaPoly.Nonce
        if let explicitNonce {
            nonce = try padExplicitNonce(explicitNonce)
        } else {
            nonce = try makeNonce(counter: outCounter)
            outCounter += 1
        }
        let sealed: ChaChaPoly.SealedBox
        if let aad {
            sealed = try ChaChaPoly.seal(plaintext, using: outKey, nonce: nonce, authenticating: aad)
        } else {
            sealed = try ChaChaPoly.seal(plaintext, using: outKey, nonce: nonce)
        }
        var out = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    func decrypt(_ ciphertextAndTag: Data, nonce explicitNonce: Data? = nil, aad: Data? = nil) throws -> Data {
        guard ciphertextAndTag.count >= 16 else {
            throw HAPError.decryptionFailed("Ciphertext shorter than Poly1305 tag")
        }
        let nonce: ChaChaPoly.Nonce
        if let explicitNonce {
            nonce = try padExplicitNonce(explicitNonce)
        } else {
            nonce = try makeNonce(counter: inCounter)
            inCounter += 1
        }
        let ct = ciphertextAndTag.prefix(ciphertextAndTag.count - 16)
        let tag = ciphertextAndTag.suffix(16)
        let box = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        if let aad {
            return try ChaChaPoly.open(box, using: inKey, authenticating: aad)
        } else {
            return try ChaChaPoly.open(box, using: inKey)
        }
    }
}

// MARK: - HAP 1024-byte Framed Session (AirPlay Control / Event / DataStream)

final class HAPSession {
    private static let frameLength = 1024
    private static let authTagLength = 16

    private var cipher: HAPChaCha20Cipher?
    private var buffer = Data()

    var isEnabled: Bool { cipher != nil }

    func enable(outputKey: Data, inputKey: Data) {
        cipher = HAPChaCha20Cipher(outKey: outputKey, inKey: inputKey, mode: .padded8Byte)
    }

    func encrypt(_ data: Data) throws -> Data {
        guard let cipher else { return data }
        let bytes = [UInt8](data)
        var out = Data()
        var offset = 0
        while offset < bytes.count {
            let chunkLen = min(Self.frameLength, bytes.count - offset)
            let chunk = Data(bytes[offset..<(offset + chunkLen)])
            offset += chunkLen

            var leLen = UInt16(chunkLen).littleEndian
            let aad = withUnsafeBytes(of: &leLen) { Data($0) }
            let encrypted = try cipher.encrypt(chunk, aad: aad)
            out.append(aad)
            out.append(encrypted)
        }
        return out
    }

    func decrypt(_ data: Data) throws -> Data {
        guard let cipher else { return data }
        buffer.append(data)
        var out = Data()
        while buffer.count >= 2 {
            let start = buffer.startIndex
            let lenBytes = Data(buffer[start..<(start + 2)])
            let frameLen = Int(UInt16(lenBytes[0]) | (UInt16(lenBytes[1]) << 8))
            let totalNeeded = 2 + frameLen + Self.authTagLength
            if buffer.count < totalNeeded {
                break
            }
            let block = Data(buffer[(start + 2)..<(start + totalNeeded)])
            buffer.removeSubrange(start..<(start + totalNeeded))
            let plain = try cipher.decrypt(block, aad: lenBytes)
            out.append(plain)
        }
        return out
    }
}

// MARK: - HKDF-SHA512

func hapHKDF(salt: String, info: String, secret: Data, length: Int = 32) -> Data {
    let key = HKDF<SHA512>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: secret),
        salt: Data(salt.utf8),
        info: Data(info.utf8),
        outputByteCount: length
    )
    return key.withUnsafeBytes { Data($0) }
}

// MARK: - SRP-6a (RFC 5054 3072-bit, g=5, SHA-512)

final class HAPSRPClient {
    private static let prime3072Hex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA6" +
        "3B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
        "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F2411" +
        "7C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" +
        "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08" +
        "CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9" +
        "DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D" +
        "04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7" +
        "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D8760273" +
        "3EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB31" +
        "43DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"

    private static let N = BigUInt(hexString: prime3072Hex)!
    private static let g = BigUInt(5)
    private static let primeByteLen = 384 // 3072 / 8

    private let username = "Pair-Setup"
    private let password: String
    private let clientPrivate: BigUInt // a
    private let clientPublic: BigUInt  // A = g^a mod N

    private(set) var sessionKey = Data()
    private(set) var clientProof = Data()

    init(pin: String, privateKeyBytes: Data) {
        self.password = pin
        self.clientPrivate = BigUInt(bigEndianData: privateKeyBytes)
        self.clientPublic = Self.g.modPow(exponent: clientPrivate, modulus: Self.N)
    }

    private static func sha512(_ parts: [Data]) -> Data {
        var hasher = SHA512()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    private static func pad(_ value: BigUInt) -> Data {
        value.toBigEndianData(minLength: primeByteLen)
    }

    func process(serverPublicKey: Data, salt: Data) throws -> (publicKey: Data, proof: Data) {
        let B = BigUInt(bigEndianData: serverPublicKey)
        guard !(B % Self.N).isZero else {
            throw HAPError.authenticationFailed("Invalid SRP server public key")
        }

        // k = H(N | PAD(g))
        let kHash = Self.sha512([Self.N.toBigEndianData(), Self.pad(Self.g)])
        let k = BigUInt(bigEndianData: kHash)

        // u = H(PAD(A) | PAD(B))
        let uHash = Self.sha512([Self.pad(clientPublic), Self.pad(B)])
        let u = BigUInt(bigEndianData: uHash)

        // x = H(s | H(I | ":" | P)) — preserve exact raw salt bytes including leading zeros
        let inner = Self.sha512([Data("\(username):\(password)".utf8)])
        let xHash = Self.sha512([salt, inner])
        let x = BigUInt(bigEndianData: xHash)

        // v = g^x mod N
        let v = Self.g.modPow(exponent: x, modulus: Self.N)

        // S = (B - k * v) ^ (a + u * x) mod N
        let kvModN = (k * v) % Self.N
        let base: BigUInt = B >= kvModN ? (B - kvModN) : (B + Self.N - kvModN)
        let exp = clientPrivate + (u * x)
        let S = base.modPow(exponent: exp, modulus: Self.N)

        // K = H(S)
        let K = Self.sha512([S.toBigEndianData()])
        self.sessionKey = K

        // M = H(H(N) XOR H(g) | H(I) | s | A | B | K)
        let hN = Self.sha512([Self.N.toBigEndianData()])
        let hG = Self.sha512([Self.g.toBigEndianData()])
        var hNxorG = Data(count: hN.count)
        for i in 0..<hN.count {
            hNxorG[i] = hN[i] ^ hG[i]
        }
        let hI = Self.sha512([Data(username.utf8)])

        let M = Self.sha512([
            hNxorG,
            hI,
            salt,
            clientPublic.toBigEndianData(),
            B.toBigEndianData(),
            K,
        ])
        self.clientProof = M

        return (clientPublic.toBigEndianData(), M)
    }
}

// MARK: - HAP Auth Handler (Pair-Setup & Pair-Verify)

enum HAPError: LocalizedError {
    case authenticationFailed(String)
    case decryptionFailed(String)
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .authenticationFailed(let m): return "Auth failed: \(m)"
        case .decryptionFailed(let m): return "Decrypt failed: \(m)"
        case .protocolError(let m): return "Protocol error: \(m)"
        }
    }
}

final class HAPAuthHandler {
    var pairingId: Data
    private var signingKey: Curve25519.Signing.PrivateKey!
    private var verifyKey: Curve25519.KeyAgreement.PrivateKey!
    private var srp: HAPSRPClient?
    private var sharedSecret = Data()
    private var setupSessionKey = Data()

    init(pairingId: Data? = nil) {
        self.pairingId = pairingId ?? Data(UUID().uuidString.lowercased().utf8)
    }

    @discardableResult
    func initialize() -> (authPublic: Data, verifyPublic: Data) {
        signingKey = Curve25519.Signing.PrivateKey()
        verifyKey = Curve25519.KeyAgreement.PrivateKey()
        return (signingKey.publicKey.rawRepresentation, verifyKey.publicKey.rawRepresentation)
    }

    // MARK: Pair-Setup

    func step1And2(pin: String, serverPublicKey: Data, salt: Data) throws -> (publicKey: Data, proof: Data) {
        let srpClient = HAPSRPClient(pin: pin, privateKeyBytes: signingKey.rawRepresentation)
        self.srp = srpClient
        return try srpClient.process(serverPublicKey: serverPublicKey, salt: salt)
    }

    func step3(displayName: String? = "Dan's TV Remote") throws -> Data {
        guard let srp else { throw HAPError.protocolError("SRP not initialized") }

        let controllerX = hapHKDF(
            salt: "Pair-Setup-Controller-Sign-Salt",
            info: "Pair-Setup-Controller-Sign-Info",
            secret: srp.sessionKey
        )
        setupSessionKey = hapHKDF(
            salt: "Pair-Setup-Encrypt-Salt",
            info: "Pair-Setup-Encrypt-Info",
            secret: srp.sessionKey
        )

        let authPub = signingKey.publicKey.rawRepresentation
        let deviceInfo = controllerX + pairingId + authPub
        let signature = try signingKey.signature(for: deviceInfo)

        var tlvItems: [(TLVTag, Data)] = [
            (.identifier, pairingId),
            (.publicKey, authPub),
            (.signature, signature),
        ]
        if let displayName {
            tlvItems.append((.name, OPACK.pack(.dict(["name": .string(displayName)]))))
        }

        let cipher = HAPChaCha20Cipher(outKey: setupSessionKey, inKey: setupSessionKey)
        return try cipher.encrypt(TLV8.write(tlvItems), nonce: Data("PS-Msg05".utf8))
    }

    func step4(encryptedData: Data) throws -> HAPCredentials {
        let cipher = HAPChaCha20Cipher(outKey: setupSessionKey, inKey: setupSessionKey)
        let decrypted = try cipher.decrypt(encryptedData, nonce: Data("PS-Msg06".utf8))
        let tlv = TLV8.read(decrypted)
        guard let atvId = tlv[TLVTag.identifier.rawValue],
              let atvPubKey = tlv[TLVTag.publicKey.rawValue] else {
            throw HAPError.authenticationFailed("Missing device identifier or public key in M6")
        }
        return HAPCredentials(
            ltpk: atvPubKey,
            ltsk: signingKey.rawRepresentation,
            atvId: atvId,
            clientId: pairingId
        )
    }

    // MARK: Pair-Verify

    func verify1(credentials: HAPCredentials, serverPublicKey: Data, encrypted: Data) throws -> Data {
        let serverKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverPublicKey)
        let shared = try verifyKey.sharedSecretFromKeyAgreement(with: serverKey)
        self.sharedSecret = shared.withUnsafeBytes { Data($0) }

        let sessionKey = hapHKDF(
            salt: "Pair-Verify-Encrypt-Salt",
            info: "Pair-Verify-Encrypt-Info",
            secret: sharedSecret
        )

        let cipher = HAPChaCha20Cipher(outKey: sessionKey, inKey: sessionKey)
        let decrypted = try cipher.decrypt(encrypted, nonce: Data("PV-Msg02".utf8))
        let tlv = TLV8.read(decrypted)

        guard let identifier = tlv[TLVTag.identifier.rawValue],
              let signature = tlv[TLVTag.signature.rawValue] else {
            throw HAPError.authenticationFailed("Missing identifier/signature in PV-Msg02")
        }
        guard identifier == credentials.atvId else {
            throw HAPError.authenticationFailed("Device identifier mismatch")
        }

        let ourPub = verifyKey.publicKey.rawRepresentation
        let info = serverPublicKey + identifier + ourPub
        let ltpk = try Curve25519.Signing.PublicKey(rawRepresentation: credentials.ltpk)
        guard ltpk.isValidSignature(signature, for: info) else {
            throw HAPError.authenticationFailed("Invalid server Ed25519 signature")
        }

        let ltsk = try Curve25519.Signing.PrivateKey(rawRepresentation: credentials.ltsk)
        let deviceInfo = ourPub + credentials.clientId + serverPublicKey
        let deviceSignature = try ltsk.signature(for: deviceInfo)

        let replyTLV = TLV8.write([
            (.identifier, credentials.clientId),
            (.signature, deviceSignature),
        ])
        return try cipher.encrypt(replyTLV, nonce: Data("PV-Msg03".utf8))
    }

    func verify2(salt: String, outputInfo: String, inputInfo: String) -> (outputKey: Data, inputKey: Data) {
        let outKey = hapHKDF(salt: salt, info: outputInfo, secret: sharedSecret)
        let inKey = hapHKDF(salt: salt, info: inputInfo, secret: sharedSecret)
        return (outKey, inKey)
    }
}
