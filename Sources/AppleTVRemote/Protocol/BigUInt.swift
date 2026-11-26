import Foundation

/// Minimal arbitrary-precision unsigned integer for 3072-bit SRP-6a modular exponentiation.
/// Stored as little-endian base-2^32 limbs for clean, overflow-safe arithmetic.
struct BigUInt: Equatable, Comparable {
    var limbs: [UInt32] // least-significant limb first, no trailing zero limbs

    static let zero = BigUInt(limbs: [])
    static let one = BigUInt(limbs: [1])

    init(limbs: [UInt32]) {
        var copy = limbs
        while copy.last == 0 { copy.removeLast() }
        self.limbs = copy
    }

    init(_ value: UInt64) {
        if value == 0 {
            self.limbs = []
        } else {
            let lo = UInt32(truncatingIfNeeded: value)
            let hi = UInt32(truncatingIfNeeded: value >> 32)
            self.limbs = hi == 0 ? [lo] : [lo, hi]
        }
    }

    init(bigEndianData data: Data) {
        let bytes = [UInt8](data)
        var result: [UInt32] = []
        var i = bytes.count
        while i > 0 {
            let start = max(0, i - 4)
            var limb: UInt32 = 0
            for b in start..<i {
                limb = (limb << 8) | UInt32(bytes[b])
            }
            result.append(limb)
            i = start
        }
        self.init(limbs: result)
    }

    init?(hexString: String) {
        let cleaned = hexString.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let padded = cleaned.count % 2 == 1 ? "0" + cleaned : cleaned
        var bytes: [UInt8] = []
        bytes.reserveCapacity(padded.count / 2)
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2)
            guard let byte = UInt8(padded[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        self.init(bigEndianData: Data(bytes))
    }

    var isZero: Bool { limbs.isEmpty }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func bit(at index: Int) -> Bool {
        let limbIndex = index / 32
        guard limbIndex < limbs.count else { return false }
        return (limbs[limbIndex] & (1 << (index % 32))) != 0
    }

    func toBigEndianData(minLength: Int = 0) -> Data {
        var bytes: [UInt8] = []
        for limb in limbs.reversed() {
            bytes.append(UInt8((limb >> 24) & 0xFF))
            bytes.append(UInt8((limb >> 16) & 0xFF))
            bytes.append(UInt8((limb >> 8) & 0xFF))
            bytes.append(UInt8(limb & 0xFF))
        }
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        if bytes.isEmpty {
            bytes = [0]
        }
        if minLength > bytes.count {
            bytes = Array(repeating: 0, count: minLength - bytes.count) + bytes
        }
        return Data(bytes)
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count
        }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[i] != rhs.limbs[i] {
                return lhs.limbs[i] < rhs.limbs[i]
            }
        }
        return false
    }

    static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var res = [UInt32](repeating: 0, count: count)
        var carry: UInt64 = 0
        for i in 0..<count {
            let a = i < lhs.limbs.count ? UInt64(lhs.limbs[i]) : 0
            let b = i < rhs.limbs.count ? UInt64(rhs.limbs[i]) : 0
            let sum = a + b + carry
            res[i] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        if carry > 0 { res.append(UInt32(truncatingIfNeeded: carry)) }
        return BigUInt(limbs: res)
    }

    /// Assumes lhs >= rhs
    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt underflow")
        var res = [UInt32](repeating: 0, count: lhs.limbs.count)
        var borrow: Int64 = 0
        for i in 0..<lhs.limbs.count {
            let a = Int64(lhs.limbs[i])
            let b = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
            var diff = a - b - borrow
            if diff < 0 {
                diff += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            res[i] = UInt32(diff)
        }
        return BigUInt(limbs: res)
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return .zero }
        var res = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            let a = UInt64(lhs.limbs[i])
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let prod = a * UInt64(rhs.limbs[j]) + UInt64(res[i + j]) + carry
                res[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            if carry > 0 {
                res[i + rhs.limbs.count] &+= UInt32(truncatingIfNeeded: carry)
            }
        }
        return BigUInt(limbs: res)
    }

    func shiftedLeft(by bits: Int) -> BigUInt {
        if isZero || bits == 0 { return self }
        let wordShift = bits / 32
        let bitShift = bits % 32
        var res = [UInt32](repeating: 0, count: limbs.count + wordShift + 1)
        if bitShift == 0 {
            for i in 0..<limbs.count {
                res[i + wordShift] = limbs[i]
            }
        } else {
            var carry: UInt32 = 0
            for i in 0..<limbs.count {
                let val = limbs[i]
                res[i + wordShift] = (val << bitShift) | carry
                carry = val >> (32 - bitShift)
            }
            if carry != 0 {
                res[limbs.count + wordShift] = carry
            }
        }
        return BigUInt(limbs: res)
    }

    static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(!rhs.isZero, "Division by zero")
        if lhs < rhs { return lhs }
        var rem = lhs
        let rhsBits = rhs.bitWidth
        while rem >= rhs {
            var shift = rem.bitWidth - rhsBits
            var candidate = rhs.shiftedLeft(by: shift)
            if candidate > rem {
                shift -= 1
                candidate = rhs.shiftedLeft(by: shift)
            }
            rem = rem - candidate
        }
        return rem
    }

    func modPow(exponent: BigUInt, modulus: BigUInt) -> BigUInt {
        if modulus == .one { return .zero }
        var result = BigUInt.one
        var base = self % modulus
        let bits = exponent.bitWidth
        for i in 0..<bits {
            if exponent.bit(at: i) {
                result = (result * base) % modulus
            }
            base = (base * base) % modulus
        }
        return result
    }
}
