import Foundation
import Security

// MARK: - ADB Wire Protocol Framing

enum ADBCommand: UInt32 {
    case cnxn = 0x4E584E43 // "CNXN"
    case auth = 0x48545541 // "AUTH"
    case open = 0x4E45504F // "OPEN"
    case okay = 0x59414B4F // "OKAY"
    case clse = 0x45534C43 // "CLSE"
    case wrte = 0x45545257 // "WRTE"
}

struct ADBPacket: Equatable {
    let command: UInt32
    let arg0: UInt32
    let arg1: UInt32
    let payload: Data

    static func checksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        for b in data {
            sum &+= UInt32(b)
        }
        return sum
    }

    func serialize() -> Data {
        var out = Data(capacity: 24 + payload.count)
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        appendLE(command)
        appendLE(arg0)
        appendLE(arg1)
        appendLE(UInt32(payload.count))
        appendLE(Self.checksum(payload))
        appendLE(command ^ 0xFFFF_FFFF)
        out.append(payload)
        return out
    }

    static func parseHeader(_ header: Data) -> (command: UInt32, arg0: UInt32, arg1: UInt32, dataLen: UInt32, checksum: UInt32, magic: UInt32)? {
        guard header.count >= 24 else { return nil }
        let bytes = [UInt8](header.prefix(24))
        func readLE(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        let cmd = readLE(0)
        let arg0 = readLE(4)
        let arg1 = readLE(8)
        let len = readLE(12)
        let csum = readLE(16)
        let magic = readLE(20)
        guard magic == (cmd ^ 0xFFFF_FFFF) else { return nil }
        return (cmd, arg0, arg1, len, csum, magic)
    }
}

enum ADBError: LocalizedError {
    case keyGenerationFailed
    case notConnected
    case handshakeFailed(String)
    case authorizationPending
    case timeout
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .keyGenerationFailed: return "Failed to create RSA key for ADB authentication"
        case .notConnected: return "ADB connection is not active"
        case .handshakeFailed(let msg): return "ADB handshake failed: \(msg)"
        case .authorizationPending: return "Accept the 'Allow USB debugging' prompt on your Fire TV."
        case .timeout: return "Timed out waiting for Fire TV ADB response"
        case .protocolError(let msg): return "ADB protocol error: \(msg)"
        }
    }
}

// MARK: - ADB RSA Key Pair & Android RSAPublicKey Formatter

final class ADBKeyPair {
    let privateKey: SecKey
    let adbPublicKeyString: String

    private init(privateKey: SecKey, adbPublicKeyString: String) {
        self.privateKey = privateKey
        self.adbPublicKeyString = adbPublicKeyString
    }

    static func loadOrCreate(directory: URL? = nil) throws -> ADBKeyPair {
        let base = directory ?? PlatformStorage.defaultConfigDirectory
        let keyURL = base.appendingPathComponent("adb_key.der")

        let privKey: SecKey
        if let der = try? Data(contentsOf: keyURL),
           let loaded = SecKeyCreateWithData(
               der as CFData,
               [
                   kSecAttrKeyType: kSecAttrKeyTypeRSA,
                   kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                   kSecAttrKeySizeInBits: 2048,
               ] as CFDictionary,
               nil
           ) {
            privKey = loaded
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        } else {
            var err: Unmanaged<CFError>?
            guard let generated = SecKeyCreateRandomKey(
                [
                    kSecAttrKeyType: kSecAttrKeyTypeRSA,
                    kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                    kSecAttrKeySizeInBits: 2048,
                ] as CFDictionary,
                &err
            ) else {
                throw ADBError.keyGenerationFailed
            }
            privKey = generated
            if let der = SecKeyCopyExternalRepresentation(privKey, nil) as Data? {
                try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                try? der.write(to: keyURL, options: [.atomic])
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            }
        }

        guard let pubKey = SecKeyCopyPublicKey(privKey),
              let pubDER = SecKeyCopyExternalRepresentation(pubKey, nil) as Data?,
              let formatted = Self.encodeAndroidADBPublicKey(pkcs1PublicKeyDER: pubDER) else {
            throw ADBError.keyGenerationFailed
        }
        return ADBKeyPair(privateKey: privKey, adbPublicKeyString: formatted)
    }

    /// Signs the 20-byte ADB AUTH token as a raw SHA-1 digest using PKCS#1 v1.5.
    func signToken(_ token: Data) throws -> Data {
        var err: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureDigestPKCS1v15SHA1,
            token as CFData,
            &err
        ) as Data? else {
            throw ADBError.handshakeFailed(err?.takeRetainedValue().localizedDescription ?? "RSA sign failed")
        }
        return sig
    }

    /// Encodes a PKCS#1 RSA public key (`SEQUENCE { INTEGER n, INTEGER e }`) into Android's
    /// 524-byte `RSAPublicKey` struct (base64 + `" DansTVRemote"`).
    static func encodeAndroidADBPublicKey(pkcs1PublicKeyDER der: Data) -> String? {
        guard let (modulusBytes, exponent) = parsePKCS1RSAPublicKey(der) else { return nil }
        let nBig = BigUInt(bigEndianData: modulusBytes)
        guard !nBig.isZero else { return nil }

        let wordCount = 64 // 2048 bits / 32 bits
        let n0 = nBig.limbs.first ?? 0
        guard n0 & 1 == 1 else { return nil }

        // Compute n0inv = -n0^(-1) mod 2^32 via Newton-Raphson
        var inv: UInt32 = 1
        for _ in 0..<5 {
            inv = inv &* (2 &- n0 &* inv)
        }
        let n0inv = 0 &- inv

        // Compute rr = (2^2048)^2 mod N = 2^4096 mod N
        let rrBig = BigUInt.one.shiftedLeft(by: 4096) % nBig

        var out = Data(capacity: 524)
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        appendLE(UInt32(wordCount))
        appendLE(n0inv)
        for i in 0..<wordCount {
            appendLE(i < nBig.limbs.count ? nBig.limbs[i] : 0)
        }
        for i in 0..<wordCount {
            appendLE(i < rrBig.limbs.count ? rrBig.limbs[i] : 0)
        }
        appendLE(exponent)

        return out.base64EncodedString() + " DansTVRemote"
    }

    private static func parsePKCS1RSAPublicKey(_ der: Data) -> (modulus: Data, exponent: UInt32)? {
        let bytes = [UInt8](der)
        var pos = 0

        func readLength() -> Int? {
            guard pos < bytes.count else { return nil }
            let first = bytes[pos]
            pos += 1
            if first & 0x80 == 0 {
                return Int(first)
            }
            let numBytes = Int(first & 0x7F)
            guard numBytes > 0, numBytes <= 4, pos + numBytes <= bytes.count else { return nil }
            var len = 0
            for _ in 0..<numBytes {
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
            // Strip ASN.1 sign-padding leading zero
            while slice.first == 0 && slice.count > 1 {
                slice.removeFirst()
            }
            return slice
        }

        guard pos < bytes.count, bytes[pos] == 0x30 else { return nil }
        pos += 1
        guard readLength() != nil else { return nil }
        guard let modulus = readInteger(), let expData = readInteger() else { return nil }
        var exp: UInt32 = 0
        for b in expData {
            exp = (exp << 8) | UInt32(b)
        }
        return (modulus, exp)
    }
}

// MARK: - Pure-Swift ADB over TCP Client

actor ADBClient {
    let host: String
    let port: UInt16

    private var connection: TCPConnection?
    private var readBuffer = Data()
    private var incomingContinuation: CheckedContinuation<Void, Error>?
    private var nextLocalId: UInt32 = 1
    private(set) var isConnected = false
    private(set) var deviceBanner: String = ""

    init(host: String, port: UInt16 = 5555) {
        self.host = host
        self.port = port
    }

    /// Validates that a raw 24-byte response begins with a genuine ADB `AUTH` or `CNXN` packet header
    /// (including `magic == command ^ 0xFFFFFFFF`), rejecting non-ADB services like PTZ cameras on port 5555.
    static func isValidADBProbeResponse(_ data: Data) -> Bool {
        guard let header = ADBPacket.parseHeader(data) else { return false }
        return header.command == ADBCommand.auth.rawValue
            || header.command == ADBCommand.cnxn.rawValue
    }

    /// Verifies that `host:port` speaks the real ADB protocol by sending a read-only `CNXN` header
    /// and checking for a valid 24-byte ADB `AUTH` or `CNXN` reply (never sends an RSA public key,
    /// so it never triggers an on-screen authorization dialog on real Fire TVs / Android TVs).
    static func probePort(host: String, port: UInt16 = 5555, timeoutSeconds: TimeInterval = 1.0) async -> Bool {
        final class ProbeState: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            private var result: Bool?
            private var continuation: CheckedContinuation<Bool, Never>?

            func setContinuation(_ cont: CheckedContinuation<Bool, Never>) {
                let immediate: Bool? = lock.withLock {
                    if let r = result {
                        return r
                    }
                    continuation = cont
                    return nil
                }
                if let immediate {
                    cont.resume(returning: immediate)
                }
            }

            func appendAndEvaluate(_ chunk: Data) -> Bool? {
                lock.withLock {
                    guard result == nil else { return nil }
                    buffer.append(chunk)
                    if buffer.count >= 24 {
                        return ADBClient.isValidADBProbeResponse(buffer)
                    }
                    return nil
                }
            }

            func finish(_ verdict: Bool) {
                let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
                    guard result == nil else { return nil }
                    result = verdict
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.resume(returning: verdict)
            }
        }

        let conn = TCPConnection(host: host, port: port, label: "adb-probe")
        let state = ProbeState()
        defer { conn.close() }

        conn.setHandlers(
            onData: { chunk in
                if let verdict = state.appendAndEvaluate(chunk) {
                    state.finish(verdict)
                }
            },
            onClosed: { _ in
                state.finish(false)
            }
        )

        do {
            try await conn.connect(timeoutSeconds: min(0.8, timeoutSeconds))
            let cnxn = ADBPacket(
                command: ADBCommand.cnxn.rawValue,
                arg0: 0x0100_0000,
                arg1: 262_144,
                payload: Data("host::DansTVRemote\0".utf8)
            )
            try await conn.send(cnxn.serialize())
        } catch {
            return false
        }

        let timeoutNs = UInt64(max(0.3, timeoutSeconds) * 1_000_000_000)
        return await withCheckedContinuation { cont in
            state.setContinuation(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                state.finish(false)
            }
        }
    }

    func connect(timeoutSeconds: TimeInterval = 20.0) async throws {
        disconnect()
        let keyPair = try ADBKeyPair.loadOrCreate()

        let conn = TCPConnection(host: host, port: port, label: "adb-\(host)")
        self.connection = conn
        conn.setHandlers(
            onData: { [weak self] chunk in
                Task { await self?.appendIncoming(chunk) }
            },
            onClosed: { [weak self] _ in
                Task { await self?.handleClosed() }
            }
        )
        try await conn.connect(timeoutSeconds: 4.0)

        // Send CNXN(version=0x01000000, maxdata=256KB, "host::\0")
        let banner = Data("host::DansTVRemote\0".utf8)
        let cnxn = ADBPacket(command: ADBCommand.cnxn.rawValue, arg0: 0x0100_0000, arg1: 262_144, payload: banner)
        try await conn.send(cnxn.serialize())

        var sentSignature = false
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let remaining = max(0.5, deadline.timeIntervalSinceNow)
            let pkt = try await readPacket(timeoutSeconds: remaining)
            if pkt.command == ADBCommand.cnxn.rawValue {
                self.deviceBanner = String(decoding: pkt.payload, as: UTF8.self)
                    .trimmingCharacters(in: .controlCharacters)
                self.isConnected = true
                AppLog.firetv.info("ADB connected to \(self.host, privacy: .public): \(self.deviceBanner, privacy: .public)")
                return
            } else if pkt.command == ADBCommand.auth.rawValue && pkt.arg0 == 1 {
                if !sentSignature {
                    sentSignature = true
                    let sig = try keyPair.signToken(pkt.payload)
                    let authResp = ADBPacket(command: ADBCommand.auth.rawValue, arg0: 2, arg1: 0, payload: sig)
                    try await conn.send(authResp.serialize())
                } else {
                    let pubPayload = Data((keyPair.adbPublicKeyString + "\0").utf8)
                    let authPub = ADBPacket(command: ADBCommand.auth.rawValue, arg0: 3, arg1: 0, payload: pubPayload)
                    try await conn.send(authPub.serialize())
                }
            }
        }
        disconnect()
        throw ADBError.authorizationPending
    }

    func disconnect() {
        isConnected = false
        connection?.close()
        connection = nil
        readBuffer.removeAll(keepingCapacity: false)
        if let cont = incomingContinuation {
            incomingContinuation = nil
            cont.resume(throwing: ADBError.notConnected)
        }
    }

    func shell(_ command: String, timeoutSeconds: TimeInterval = 5.0) async throws -> String {
        guard let conn = connection, isConnected else {
            throw ADBError.notConnected
        }
        let localId = nextLocalId
        nextLocalId &+= 1
        if nextLocalId == 0 { nextLocalId = 1 }

        let openPayload = Data("shell:\(command)\0".utf8)
        let openPkt = ADBPacket(command: ADBCommand.open.rawValue, arg0: localId, arg1: 0, payload: openPayload)
        try await conn.send(openPkt.serialize())

        var output = Data()
        var remoteId: UInt32 = 0
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            let remaining = max(0.3, deadline.timeIntervalSinceNow)
            let pkt = try await readPacket(timeoutSeconds: remaining)
            if pkt.arg1 != localId && pkt.command != ADBCommand.clse.rawValue {
                continue
            }
            switch pkt.command {
            case ADBCommand.okay.rawValue:
                remoteId = pkt.arg0
            case ADBCommand.wrte.rawValue:
                remoteId = pkt.arg0
                output.append(pkt.payload)
                let ack = ADBPacket(command: ADBCommand.okay.rawValue, arg0: localId, arg1: remoteId, payload: Data())
                try await conn.send(ack.serialize())
            case ADBCommand.clse.rawValue:
                if pkt.arg1 == localId || pkt.arg0 == remoteId {
                    let closeAck = ADBPacket(command: ADBCommand.clse.rawValue, arg0: localId, arg1: pkt.arg0, payload: Data())
                    try? await conn.send(closeAck.serialize())
                    return String(decoding: output, as: UTF8.self)
                }
            default:
                break
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    // MARK: - Buffered Packet Reader

    private func appendIncoming(_ chunk: Data) {
        readBuffer.append(chunk)
        if let cont = incomingContinuation {
            incomingContinuation = nil
            cont.resume()
        }
    }

    private func handleClosed() {
        isConnected = false
        if let cont = incomingContinuation {
            incomingContinuation = nil
            cont.resume(throwing: ADBError.notConnected)
        }
    }

    private func readExact(_ count: Int, timeoutSeconds: TimeInterval) async throws -> Data {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while readBuffer.count < count {
            guard connection != nil else { throw ADBError.notConnected }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { throw ADBError.timeout }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                self.incomingContinuation = cont
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0.05, remaining) * 1_000_000_000))
                    await self?.timeoutIncomingWait()
                }
            }
        }
        let start = readBuffer.startIndex
        let out = Data(readBuffer[start..<(start + count)])
        readBuffer.removeSubrange(start..<(start + count))
        return out
    }

    private func timeoutIncomingWait() {
        if let cont = incomingContinuation {
            incomingContinuation = nil
            cont.resume(throwing: ADBError.timeout)
        }
    }

    private func readPacket(timeoutSeconds: TimeInterval) async throws -> ADBPacket {
        let header = try await readExact(24, timeoutSeconds: timeoutSeconds)
        guard let parsed = ADBPacket.parseHeader(header) else {
            throw ADBError.protocolError("Invalid ADB packet header magic")
        }
        let payload: Data
        if parsed.dataLen > 0 {
            payload = try await readExact(Int(parsed.dataLen), timeoutSeconds: timeoutSeconds)
        } else {
            payload = Data()
        }
        return ADBPacket(command: parsed.command, arg0: parsed.arg0, arg1: parsed.arg1, payload: payload)
    }
}
