import Foundation

// MARK: - Minimal Protobuf Wire Format Encoder / Decoder

struct ProtoWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeTag(field: Int, wireType: UInt64) {
        writeVarint((UInt64(field) << 3) | wireType)
    }

    mutating func writeInt(field: Int, value: Int64) {
        writeTag(field: field, wireType: 0)
        writeVarint(UInt64(bitPattern: value))
    }

    mutating func writeUInt(field: Int, value: UInt64) {
        writeTag(field: field, wireType: 0)
        writeVarint(value)
    }

    mutating func writeBool(field: Int, value: Bool) {
        writeTag(field: field, wireType: 0)
        writeVarint(value ? 1 : 0)
    }

    mutating func writeDouble(field: Int, value: Double) {
        writeTag(field: field, wireType: 1)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    mutating func writeString(field: Int, value: String) {
        writeBytes(field: field, value: Data(value.utf8))
    }

    mutating func writeBytes(field: Int, value: Data) {
        writeTag(field: field, wireType: 2)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func writeMessage(field: Int, _ build: (inout ProtoWriter) -> Void) {
        var sub = ProtoWriter()
        build(&sub)
        writeBytes(field: field, value: sub.data)
    }
}

struct ProtoReader {
    enum FieldValue {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes(Data)
        case fixed32(UInt32)

        var intValue: Int64? {
            if case .varint(let v) = self { return Int64(bitPattern: v) }
            return nil
        }

        var boolValue: Bool? {
            if case .varint(let v) = self { return v != 0 }
            return nil
        }

        var doubleValue: Double? {
            if case .fixed64(let bits) = self { return Double(bitPattern: bits) }
            return nil
        }

        var floatValue: Float? {
            if case .fixed32(let bits) = self { return Float(bitPattern: bits) }
            return nil
        }

        var dataValue: Data? {
            if case .bytes(let d) = self { return d }
            return nil
        }

        var stringValue: String? {
            if case .bytes(let d) = self { return String(decoding: d, as: UTF8.self) }
            return nil
        }
    }

    let fields: [(Int, FieldValue)]

    init(data: Data) {
        var parsed: [(Int, FieldValue)] = []
        let bytes = [UInt8](data)
        var pos = 0

        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while pos < bytes.count {
                let b = bytes[pos]
                pos += 1
                result |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 { return result }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }

        while pos < bytes.count {
            guard let tag = readVarint() else { break }
            let fieldNumber = Int(tag >> 3)
            let wireType = tag & 0x07
            switch wireType {
            case 0:
                guard let v = readVarint() else { pos = bytes.count; break }
                parsed.append((fieldNumber, .varint(v)))
            case 1:
                guard pos + 8 <= bytes.count else { pos = bytes.count; break }
                var bits: UInt64 = 0
                for i in 0..<8 { bits |= UInt64(bytes[pos + i]) << (8 * i) }
                pos += 8
                parsed.append((fieldNumber, .fixed64(bits)))
            case 2:
                guard let len = readVarint(), pos + Int(len) <= bytes.count else { pos = bytes.count; break }
                let d = Data(bytes[pos..<(pos + Int(len))])
                pos += Int(len)
                parsed.append((fieldNumber, .bytes(d)))
            case 5:
                guard pos + 4 <= bytes.count else { pos = bytes.count; break }
                var bits: UInt32 = 0
                for i in 0..<4 { bits |= UInt32(bytes[pos + i]) << (8 * i) }
                pos += 4
                parsed.append((fieldNumber, .fixed32(bits)))
            default:
                pos = bytes.count
            }
        }
        self.fields = parsed
    }

    func first(_ field: Int) -> FieldValue? {
        fields.first(where: { $0.0 == field })?.1
    }

    func all(_ field: Int) -> [FieldValue] {
        fields.filter { $0.0 == field }.map(\.1)
    }
}

// MARK: - Varint Framing Helpers

enum ProtoVarint {
    static func encode(_ number: Int) -> Data {
        var w = ProtoWriter()
        w.writeVarint(UInt64(number))
        return w.data
    }

    static func decode(from data: Data) -> (value: Int, rest: Data)? {
        let bytes = [UInt8](data)
        var result: UInt64 = 0
        var shift: UInt64 = 0
        for (idx, b) in bytes.enumerated() {
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 {
                return (Int(result), data.dropFirst(idx + 1))
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }
}

// MARK: - MRP Message Builders & Decoders

enum MRPMessageType: Int64 {
    case sendCommand = 1
    case sendCommandResult = 2
    case setState = 4
    case setArtwork = 5
    case sendHIDEvent = 8
    case deviceInfo = 15
    case clientUpdatesConfig = 16
    case keyboardMessage = 23
    case getKeyboardSession = 24
    case playbackQueueRequest = 32
    case setConnectionState = 38
    case wakeDevice = 41
    case generic = 42
    case setNowPlayingClient = 46
    case setNowPlayingPlayer = 47
    case removeClient = 53
    case removePlayer = 54
    case updateClient = 55
    case updateContentItem = 56
    case updateContentItemArtwork = 57
}

enum MRPMessageBuilder {
    static func wrap(
        type: MRPMessageType,
        identifier: String? = UUID().uuidString.uppercased(),
        extensionField: Int? = nil,
        extensionBody: ((inout ProtoWriter) -> Void)? = nil
    ) -> Data {
        var w = ProtoWriter()
        w.writeInt(field: 1, value: type.rawValue)
        if let identifier {
            w.writeString(field: 2, value: identifier)
        }
        w.writeInt(field: 4, value: 0) // errorCode = 0
        w.writeString(field: 85, value: UUID().uuidString.uppercased()) // uniqueIdentifier
        if let ext = extensionField, let body = extensionBody {
            w.writeMessage(field: ext, body)
        }
        return w.data
    }

    static func deviceInfo(name: String, clientIdentifier: String) -> Data {
        wrap(type: .deviceInfo, extensionField: 20) { info in
            info.writeString(field: 1, value: clientIdentifier)
            info.writeString(field: 2, value: name)
            info.writeString(field: 3, value: "iPhone")
            info.writeString(field: 4, value: "21E213")
            info.writeString(field: 5, value: "com.apple.TVRemote")
            info.writeString(field: 6, value: "344.28")
            info.writeInt(field: 7, value: 1)
            info.writeUInt(field: 8, value: 108)
            info.writeBool(field: 9, value: true)
            info.writeBool(field: 10, value: true)
            info.writeString(field: 12, value: "com.apple.TVMusic")
            info.writeBool(field: 13, value: true)
            info.writeBool(field: 14, value: true)
            info.writeBool(field: 15, value: true)
            info.writeUInt(field: 17, value: 2)
            info.writeInt(field: 21, value: 1) // iPhone
            info.writeUInt(field: 22, value: 1)
        }
    }

    static func setConnectionStateConnected() -> Data {
        wrap(type: .setConnectionState, identifier: nil, extensionField: 42) { m in
            m.writeInt(field: 1, value: 2) // Connected
        }
    }

    static func clientUpdatesConfig() -> Data {
        wrap(type: .clientUpdatesConfig, extensionField: 21) { c in
            c.writeBool(field: 1, value: true)  // artworkUpdates
            c.writeBool(field: 2, value: true)  // nowPlayingUpdates
            c.writeBool(field: 3, value: true)  // volumeUpdates
            c.writeBool(field: 4, value: true)  // keyboardUpdates
            c.writeBool(field: 5, value: true)  // outputDeviceUpdates
        }
    }

    static func getKeyboardSession() -> Data {
        wrap(type: .getKeyboardSession)
    }

    static func playbackQueueRequest(location: Int, width: Double = 300, height: Double = 300) -> Data {
        wrap(type: .playbackQueueRequest, extensionField: 37) { r in
            r.writeInt(field: 1, value: Int64(location))
            r.writeInt(field: 2, value: 1)
            r.writeBool(field: 3, value: true)     // includeMetadata
            r.writeDouble(field: 4, value: width)  // artworkWidth
            r.writeDouble(field: 5, value: height) // artworkHeight
            r.writeBool(field: 13, value: true)    // returnContentItemAssetsInUserCompletion
            r.writeBool(field: 15, value: true)    // includeInfo
        }
    }

    static func seekToPosition(_ positionSeconds: Double) -> Data {
        wrap(type: .sendCommand, extensionField: 6) { cmd in
            cmd.writeInt(field: 1, value: 45) // SeekToPlaybackPosition
            cmd.writeMessage(field: 2) { opts in
                opts.writeDouble(field: 9, value: positionSeconds)
            }
        }
    }

    static func genericHeartbeat() -> Data {
        wrap(type: .generic)
    }

    /// Raw HID event (e.g. Consumer Page 0x0C, Mute 0xE2 for HDMI-CEC mute toggle).
    static func sendHIDEvent(usagePage: UInt16, usage: UInt16, down: Bool) -> Data {
        let absTime = Data([0x43, 0x89, 0x22, 0xcf, 0x08, 0x02, 0x00, 0x00])
        let padding = Data([
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x02, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00,
            0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00
        ])
        let payload = Data([
            UInt8(usagePage >> 8), UInt8(usagePage & 0xFF),
            UInt8(usage >> 8), UInt8(usage & 0xFF),
            0x00, down ? 0x01 : 0x00
        ])
        let trailer = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00])
        let eventData = absTime + padding + payload + trailer

        return wrap(type: .sendHIDEvent, identifier: nil, extensionField: 13) { m in
            m.writeBytes(field: 1, value: eventData)
        }
    }

    static func sendMediaCommand(_ commandId: Int64) -> Data {
        wrap(type: .sendCommand, extensionField: 6) { cmd in
            cmd.writeInt(field: 1, value: commandId)
        }
    }
}

// MARK: - Decoded MRP Structures

struct MRPContentMetadata {
    var title: String?
    var subtitle: String?
    var albumName: String?
    var trackArtistName: String?
    var seriesName: String?
    var duration: Double?
    var elapsedTime: Double?
    var elapsedTimeTimestamp: Double?
    var playbackRate: Float?
    var mediaType: Int64?
    var artworkAvailable: Bool?

    mutating func merge(from other: MRPContentMetadata) {
        if let v = other.title { title = v }
        if let v = other.subtitle { subtitle = v }
        if let v = other.albumName { albumName = v }
        if let v = other.trackArtistName { trackArtistName = v }
        if let v = other.seriesName { seriesName = v }
        if let v = other.duration { duration = v }
        if let v = other.elapsedTime { elapsedTime = v }
        if let v = other.elapsedTimeTimestamp { elapsedTimeTimestamp = v }
        if let v = other.playbackRate { playbackRate = v }
        if let v = other.mediaType { mediaType = v }
        if let v = other.artworkAvailable { artworkAvailable = v }
    }

    static func parse(_ data: Data) -> MRPContentMetadata {
        let r = ProtoReader(data: data)
        var m = MRPContentMetadata()
        m.title = r.first(1)?.stringValue
        m.subtitle = r.first(2)?.stringValue
        m.albumName = r.first(6)?.stringValue
        m.trackArtistName = r.first(7)?.stringValue
        m.duration = r.first(14)?.doubleValue
        m.artworkAvailable = r.first(19)?.boolValue
        m.elapsedTime = r.first(35)?.doubleValue
        m.playbackRate = r.first(39)?.floatValue
        m.seriesName = r.first(63)?.stringValue
        m.mediaType = r.first(64)?.intValue
        m.elapsedTimeTimestamp = r.first(74)?.doubleValue
        return m
    }

    /// Parses legacy MRP NowPlayingInfo (SetStateMessage field 1) as fallback metadata.
    static func parseNowPlayingInfo(_ data: Data) -> MRPContentMetadata {
        let r = ProtoReader(data: data)
        var m = MRPContentMetadata()
        m.albumName = r.first(1)?.stringValue
        m.trackArtistName = r.first(2)?.stringValue
        m.duration = r.first(3)?.doubleValue
        m.elapsedTime = r.first(4)?.doubleValue
        m.playbackRate = r.first(6)?.floatValue
        m.title = r.first(9)?.stringValue
        m.elapsedTimeTimestamp = r.first(10)?.doubleValue
        return m
    }
}

struct MRPContentItem {
    var identifier: String
    var metadata: MRPContentMetadata
    var artworkData: Data?

    static func parse(_ data: Data) -> MRPContentItem {
        let r = ProtoReader(data: data)
        let id = r.first(1)?.stringValue ?? ""
        let meta = r.first(2)?.dataValue.map(MRPContentMetadata.parse) ?? MRPContentMetadata()
        let art = r.first(3)?.dataValue
        return MRPContentItem(identifier: id, metadata: meta, artworkData: art)
    }
}

struct MRPPlayerPath {
    var clientBundleId: String
    var clientDisplayName: String?
    var playerId: String
    var playerDisplayName: String?

    static func parse(_ data: Data) -> MRPPlayerPath {
        let r = ProtoReader(data: data)
        var bundle = ""
        var clientName: String?
        if let clientData = r.first(2)?.dataValue {
            let cr = ProtoReader(data: clientData)
            bundle = cr.first(2)?.stringValue ?? ""
            clientName = cr.first(7)?.stringValue
        }
        var pid = "MediaRemote-DefaultPlayer"
        var pName: String?
        if let playerData = r.first(3)?.dataValue {
            let pr = ProtoReader(data: playerData)
            if let id = pr.first(1)?.stringValue, !id.isEmpty { pid = id }
            pName = pr.first(2)?.stringValue
        }
        return MRPPlayerPath(
            clientBundleId: bundle,
            clientDisplayName: clientName,
            playerId: pid,
            playerDisplayName: pName
        )
    }
}
