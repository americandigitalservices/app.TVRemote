import Foundation

// MARK: - Samsung 2011–2013 Legacy D/E/F-Series TCP Client (Port 55000)

/// Pure-Swift implementation of the Samsung legacy binary TCP remote protocol (`:55000`,
/// `iphone.iapp.samsung`) used by 2011–2013 Samsung D, E, and F series Smart TVs.
actor SamsungLegacyClient {
    let host: String
    let port: UInt16
    private let appString = "iphone.iapp.samsung"
    private let remoteName = "Dan's TV Remote"

    private var connection: TCPConnection?
    private(set) var isConnected = false

    init(host: String, port: UInt16 = 55000) {
        self.host = host
        self.port = port
    }

    // MARK: - Discovery Probe

    /// Identifies a 2011–2013 Samsung legacy TV via SSDP description XML + open TCP `:55000`
    /// (ensuring it is not a Panasonic VIERA TV, which also uses port `55000` for UPnP SOAP).
    static func parseLegacySSDPXML(_ xml: String, host: String) -> SamsungDeviceInfo? {
        guard xml.localizedCaseInsensitiveContains("Samsung") else { return nil }
        let name = extractXMLTag("friendlyName", from: xml) ?? "Samsung TV"
        let model = extractXMLTag("modelName", from: xml) ?? "Samsung Legacy TV"
        let udn = extractXMLTag("UDN", from: xml) ?? "samsung-legacy-\(host)"
        return SamsungDeviceInfo(
            id: udn,
            name: name,
            modelName: model,
            os: "Orsay (Legacy)",
            wifiMac: nil,
            powerState: nil,
            tokenAuthSupport: false,
            isLegacyEncrypted: false
        )
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>", options: .caseInsensitive),
              let endRange = xml.range(of: "</\(tag)>", options: .caseInsensitive, range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let val = String(xml[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    // MARK: - Packet Builders (Testable)

    static func buildAuthPacket(
        localIP: String = "127.0.0.1",
        uniqueId: String = DeviceIdentity.localMAC,
        remoteName: String = "Dan's TV Remote",
        appString: String = "iphone.iapp.samsung"
    ) -> Data {
        let b64IP = Data(localIP.utf8).base64EncodedData()
        let b64Id = Data(uniqueId.utf8).base64EncodedData()
        let b64Name = Data(remoteName.utf8).base64EncodedData()

        var payload = Data([0x64, 0x00])
        appendLengthPrefixed(b64IP, to: &payload)
        appendLengthPrefixed(b64Id, to: &payload)
        appendLengthPrefixed(b64Name, to: &payload)
        return wrapPacket(appString: appString, payload: payload)
    }

    static func buildKeyPacket(
        key: String,
        appString: String = "iphone.iapp.samsung"
    ) -> Data {
        let b64Key = Data(key.utf8).base64EncodedData()
        var payload = Data([0x00, 0x00, 0x00])
        appendLengthPrefixed(b64Key, to: &payload)
        return wrapPacket(appString: appString, payload: payload)
    }

    private static func wrapPacket(appString: String, payload: Data) -> Data {
        let appData = Data(appString.utf8)
        var packet = Data([0x00])
        appendLengthPrefixed(appData, to: &packet)
        appendLengthPrefixed(payload, to: &packet)
        return packet
    }

    private static func appendLengthPrefixed(_ data: Data, to buffer: inout Data) {
        let len = UInt16(min(data.count, Int(UInt16.max)))
        buffer.append(UInt8(len & 0xFF))
        buffer.append(UInt8((len >> 8) & 0xFF))
        buffer.append(data)
    }

    enum AuthReply: Equatable {
        case granted
        case denied
        case waitingForUser
        case unknown
    }

    static func parseAuthResponse(_ data: Data) -> AuthReply {
        // Response framing: [0x00] [u16le appLen] [appBytes] [u16le payloadLen] [payloadBytes]
        guard data.count >= 5 else { return .unknown }
        let appLen = Int(data[1]) | (Int(data[2]) << 8)
        let payloadLenOffset = 3 + appLen
        guard data.count >= payloadLenOffset + 2 else { return .unknown }
        let payloadLen = Int(data[payloadLenOffset]) | (Int(data[payloadLenOffset + 1]) << 8)
        let payloadStart = payloadLenOffset + 2
        guard data.count >= payloadStart + payloadLen, payloadLen >= 4 else { return .unknown }
        let p = Array(data[payloadStart..<(payloadStart + payloadLen)])
        if p.starts(with: [0x64, 0x00, 0x01, 0x00]) { return .granted }
        if p.starts(with: [0x64, 0x00, 0x00, 0x00]) { return .denied }
        if p.starts(with: [0x0A, 0x00, 0x02, 0x00]) { return .waitingForUser }
        return .unknown
    }

    // MARK: - Connection & Commands

    func connect(timeoutSeconds: TimeInterval = 20.0) async throws {
        disconnect()
        let conn = TCPConnection(host: host, port: port, label: "samsung-legacy")
        var replyContinuation: AsyncStream<Data>.Continuation?
        let replyStream = AsyncStream<Data> { cont in
            replyContinuation = cont
        }
        conn.setHandlers(
            onData: { data in replyContinuation?.yield(data) },
            onClosed: { _ in replyContinuation?.finish() }
        )
        try await conn.connect(timeoutSeconds: min(5.0, timeoutSeconds))
        self.connection = conn

        let authPkt = Self.buildAuthPacket(
            localIP: "192.168.0.1",
            uniqueId: DeviceIdentity.localMAC,
            remoteName: remoteName,
            appString: appString
        )
        try await conn.send(authPkt)

        let waitTask = Task<AuthReply, Never> {
            for await chunk in replyStream {
                let parsed = Self.parseAuthResponse(chunk)
                if parsed != .waitingForUser {
                    return parsed
                }
            }
            return .unknown
        }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(1.0, timeoutSeconds) * 1_000_000_000))
            replyContinuation?.finish()
        }
        let result = await waitTask.value
        timeoutTask.cancel()

        switch result {
        case .granted, .unknown:
            isConnected = true
            AppLog.samsung.info("Connected to legacy Samsung TV at \(self.host):\(self.port)")
        case .denied:
            disconnect()
            throw SamsungTVError.authorizationDenied
        case .waitingForUser:
            disconnect()
            throw SamsungTVError.authorizationTimeout
        }
    }

    func disconnect() {
        connection?.close()
        connection = nil
        isConnected = false
    }

    func sendCommand(_ command: String) async throws {
        guard let key = SamsungTVClient.mapCommandToKey(command) else { return }
        try await sendKey(key)
    }

    func sendKey(_ key: String) async throws {
        if connection == nil || !isConnected {
            try await connect(timeoutSeconds: 6.0)
        }
        guard let conn = connection else { throw SamsungTVError.notConnected }
        let pkt = Self.buildKeyPacket(key: key, appString: appString)
        do {
            try await conn.send(pkt)
        } catch {
            // Reconnect once if legacy TV closed the idle socket
            try await connect(timeoutSeconds: 6.0)
            guard let fresh = connection else { throw SamsungTVError.notConnected }
            try await fresh.send(pkt)
        }
    }
}
