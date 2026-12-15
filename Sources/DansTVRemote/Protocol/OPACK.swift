import Foundation

enum OPACKValue: Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case data(Data)
    case uuid(UUID)
    case array([OPACKValue])
    case dict([String: OPACKValue])

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var dataValue: Data? {
        if case .data(let d) = self { return d }
        return nil
    }

    var intValue: Int64? {
        switch self {
        case .int(let v): return v
        case .uint(let v): return Int64(bitPattern: v)
        default: return nil
        }
    }

    var dictValue: [String: OPACKValue]? {
        if case .dict(let d) = self { return d }
        return nil
    }

    var arrayValue: [OPACKValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

enum OPACK {
    static func pack(_ value: OPACKValue) -> Data {
        var objectList: [Data] = []
        return packValue(value, objectList: &objectList)
    }

    private static func packValue(_ value: OPACKValue, objectList: inout [Data]) -> Data {
        var packed = Data()

        switch value {
        case .null:
            packed.append(0x04)
        case .bool(let b):
            packed.append(b ? 0x01 : 0x02)
        case .uuid(let u):
            packed.append(0x05)
            withUnsafeBytes(of: u.uuid) { packed.append(contentsOf: $0) }
        case .int(let n):
            if n >= 0 && n < 0x28 {
                packed.append(UInt8(n + 8))
            } else if n >= 0 && n <= 0xFF {
                packed.append(0x30)
                packed.append(UInt8(n))
            } else if n >= 0 && n <= 0xFFFF {
                packed.append(0x31)
                var le = UInt16(n).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else if n >= 0 && n <= 0xFFFF_FFFF {
                packed.append(0x32)
                var le = UInt32(n).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else {
                packed.append(0x33)
                var le = n.littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            }
        case .uint(let n):
            if n < 0x28 {
                packed.append(UInt8(n + 8))
            } else if n <= 0xFF {
                packed.append(0x30)
                packed.append(UInt8(n))
            } else if n <= 0xFFFF {
                packed.append(0x31)
                var le = UInt16(n).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else if n <= 0xFFFF_FFFF {
                packed.append(0x32)
                var le = UInt32(n).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else {
                packed.append(0x33)
                var le = n.littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            }
        case .double(let d):
            packed.append(0x36)
            var bits = d.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { packed.append(contentsOf: $0) }
        case .string(let s):
            let encoded = Data(s.utf8)
            let len = encoded.count
            if len <= 0x20 {
                packed.append(UInt8(0x40 + len))
            } else if len <= 0xFF {
                packed.append(0x61)
                packed.append(UInt8(len))
            } else if len <= 0xFFFF {
                packed.append(0x62)
                var le = UInt16(len).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else {
                packed.append(0x64)
                var le = UInt32(len).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            }
            packed.append(encoded)
        case .data(let d):
            let len = d.count
            if len <= 0x20 {
                packed.append(UInt8(0x70 + len))
            } else if len <= 0xFF {
                packed.append(0x91)
                packed.append(UInt8(len))
            } else if len <= 0xFFFF {
                packed.append(0x92)
                var le = UInt16(len).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            } else {
                packed.append(0x93)
                var le = UInt32(len).littleEndian
                withUnsafeBytes(of: &le) { packed.append(contentsOf: $0) }
            }
            packed.append(d)
        case .array(let arr):
            packed.append(UInt8(0xD0 + min(arr.count, 0x0F)))
            for item in arr {
                packed.append(packValue(item, objectList: &objectList))
            }
            if arr.count >= 0x0F {
                packed.append(0x03)
            }
        case .dict(let dict):
            packed.append(UInt8(0xE0 + min(dict.count, 0x0F)))
            for (k, v) in dict {
                packed.append(packValue(.string(k), objectList: &objectList))
                packed.append(packValue(v, objectList: &objectList))
            }
            if dict.count >= 0x0F {
                packed.append(0x03)
            }
        }

        // Reuse if already in objectList (containers are never indexed, matching unpackValue)
        let isContainer: Bool
        switch value {
        case .array, .dict: isContainer = true
        default: isContainer = false
        }
        if !isContainer {
            if let idx = objectList.firstIndex(of: packed) {
                if idx < 0x21 {
                    return Data([UInt8(0xA0 + idx)])
                } else if idx <= 0xFF {
                    return Data([0xC1, UInt8(idx)])
                } else if idx <= 0xFFFF {
                    var out = Data([0xC2])
                    var le = UInt16(idx).littleEndian
                    withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
                    return out
                }
            } else if packed.count > 1 {
                objectList.append(packed)
            }
        }

        return packed
    }

    static func unpack(_ data: Data) throws -> OPACKValue {
        var offset = 0
        var objectList: [OPACKValue] = []
        let bytes = [UInt8](data)
        return try unpackValue(bytes, offset: &offset, objectList: &objectList)
    }

    private static func readUIntLE(_ bytes: [UInt8], offset: inout Int, count: Int) throws -> UInt64 {
        guard offset + count <= bytes.count else {
            throw HAPError.protocolError("Unexpected EOF in OPACK integer")
        }
        var value: UInt64 = 0
        for i in 0..<count {
            value |= UInt64(bytes[offset + i]) << (8 * i)
        }
        offset += count
        return value
    }

    private static func unpackValue(
        _ bytes: [UInt8],
        offset: inout Int,
        objectList: inout [OPACKValue]
    ) throws -> OPACKValue {
        guard offset < bytes.count else {
            throw HAPError.protocolError("Unexpected EOF in OPACK")
        }
        let tag = bytes[offset]
        offset += 1

        var value: OPACKValue
        var addToList = true

        switch tag {
        case 0x01:
            value = .bool(true); addToList = false
        case 0x02:
            value = .bool(false); addToList = false
        case 0x04:
            value = .null; addToList = false
        case 0x05:
            guard offset + 16 <= bytes.count else { throw HAPError.protocolError("OPACK UUID EOF") }
            let slice = Array(bytes[offset..<(offset + 16)])
            offset += 16
            let uuid = NSUUID(uuidBytes: slice) as UUID
            value = .uuid(uuid)
        case 0x06:
            let v = try readUIntLE(bytes, offset: &offset, count: 8)
            value = .uint(v)
        case 0x08...0x2F:
            value = .int(Int64(tag) - 8); addToList = false
        case 0x35:
            let bits = UInt32(try readUIntLE(bytes, offset: &offset, count: 4))
            value = .double(Double(Float(bitPattern: bits)))
        case 0x36:
            let bits = try readUIntLE(bytes, offset: &offset, count: 8)
            value = .double(Double(bitPattern: bits))
        case 0x30...0x33:
            let numBytes = 1 << Int(tag & 0x0F)
            let v = try readUIntLE(bytes, offset: &offset, count: numBytes)
            value = .uint(v)
        case 0x40...0x60:
            let len = Int(tag - 0x40)
            guard offset + len <= bytes.count else { throw HAPError.protocolError("OPACK string EOF") }
            let s = String(decoding: bytes[offset..<(offset + len)], as: UTF8.self)
            offset += len
            value = .string(s)
        case 0x61...0x64:
            let numBytes = Int(tag & 0x0F)
            let len = Int(try readUIntLE(bytes, offset: &offset, count: numBytes))
            guard offset + len <= bytes.count else { throw HAPError.protocolError("OPACK string EOF") }
            let s = String(decoding: bytes[offset..<(offset + len)], as: UTF8.self)
            offset += len
            value = .string(s)
        case 0x70...0x90:
            let len = Int(tag - 0x70)
            guard offset + len <= bytes.count else { throw HAPError.protocolError("OPACK data EOF") }
            let d = Data(bytes[offset..<(offset + len)])
            offset += len
            value = .data(d)
        case 0x91...0x94:
            let numBytes = 1 << Int((tag & 0x0F) - 1)
            let len = Int(try readUIntLE(bytes, offset: &offset, count: numBytes))
            guard offset + len <= bytes.count else { throw HAPError.protocolError("OPACK data EOF") }
            let d = Data(bytes[offset..<(offset + len)])
            offset += len
            value = .data(d)
        case 0xA0...0xC0:
            let idx = Int(tag - 0xA0)
            guard idx < objectList.count else { throw HAPError.protocolError("OPACK UID OOB: \(idx)") }
            return objectList[idx]
        case 0xC1...0xC4:
            let numBytes = Int(tag - 0xC0)
            let idx = Int(try readUIntLE(bytes, offset: &offset, count: numBytes))
            guard idx < objectList.count else { throw HAPError.protocolError("OPACK UID OOB: \(idx)") }
            return objectList[idx]
        case 0xD0...0xDF:
            let count = Int(tag & 0x0F)
            var arr: [OPACKValue] = []
            if count == 0x0F {
                while offset < bytes.count && bytes[offset] != 0x03 {
                    arr.append(try unpackValue(bytes, offset: &offset, objectList: &objectList))
                }
                if offset < bytes.count && bytes[offset] == 0x03 { offset += 1 }
            } else {
                for _ in 0..<count {
                    arr.append(try unpackValue(bytes, offset: &offset, objectList: &objectList))
                }
            }
            value = .array(arr); addToList = false
        case 0xE0...0xEF:
            let count = Int(tag & 0x0F)
            var dict: [String: OPACKValue] = [:]
            if count == 0x0F {
                while offset < bytes.count && bytes[offset] != 0x03 {
                    let k = try unpackValue(bytes, offset: &offset, objectList: &objectList)
                    let v = try unpackValue(bytes, offset: &offset, objectList: &objectList)
                    if let ks = k.stringValue { dict[ks] = v }
                }
                if offset < bytes.count && bytes[offset] == 0x03 { offset += 1 }
            } else {
                for _ in 0..<count {
                    let k = try unpackValue(bytes, offset: &offset, objectList: &objectList)
                    let v = try unpackValue(bytes, offset: &offset, objectList: &objectList)
                    if let ks = k.stringValue { dict[ks] = v }
                }
            }
            value = .dict(dict); addToList = false
        default:
            throw HAPError.protocolError(String(format: "Unsupported OPACK tag: 0x%02X", tag))
        }

        if addToList && !objectList.contains(value) {
            objectList.append(value)
        }
        return value
    }
}
