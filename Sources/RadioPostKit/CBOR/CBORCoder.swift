// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Deterministic CBOR encoder and strict decoder (RP-0 §4.1, RFC 8949 §4.2.1).
///
/// Shortest heads, definite lengths only, map keys sorted by encoded bytes,
/// no floats, no tags. The decoder refuses anything not already in deterministic form.
public enum CBOR {
    /// Lists and maps nested deeper than this are refused, far past what RadioPost uses, so that
    /// hostile bytes cannot exhaust the stack.
    private static let maxDepth = 32

    public static func encode(_ value: CBORValue) -> Data {
        var out = Data()
        encode(value, into: &out)
        return out
    }

    public static func decode(_ data: Data) throws -> CBORValue {
        // Offsets count from 0; a slice's do not.
        let data = data.startIndex == 0 ? data : Data(data)
        var offset = 0
        let value = try decodeItem(data, offset: &offset, depth: 0)
        if offset != data.count {
            throw CBORError("bytes after the item")
        }
        return value
    }

    // MARK: - Encode

    private static func encode(_ value: CBORValue, into out: inout Data) {
        switch value {
        case .bool(true):
            out.append(0xF5)
        case .bool(false):
            out.append(0xF4)
        case .null:
            out.append(0xF6)
        case .unsigned(let n):
            encodeHead(major: 0, value: n, into: &out)
        case .negative(let v):
            // Major 1 encodes n where the value is -1 - n.
            precondition(v < 0)
            let n = UInt64(bitPattern: -1 - v)
            encodeHead(major: 1, value: n, into: &out)
        case .bytes(let bytes):
            encodeHead(major: 2, value: UInt64(bytes.count), into: &out)
            out.append(bytes)
        case .text(let string):
            let raw = Data(string.utf8)
            encodeHead(major: 3, value: UInt64(raw.count), into: &out)
            out.append(raw)
        case .array(let items):
            encodeHead(major: 4, value: UInt64(items.count), into: &out)
            for item in items {
                encode(item, into: &out)
            }
        case .map(let map):
            let items = map.map { (key: encode($0.key), value: encode($0.value)) }
                .sorted { $0.key.lexicographicallyPrecedes($1.key) }
            // Duplicate keys are a programmer error; sorted equal keys would share a key encoding.
            for pair in zip(items, items.dropFirst()) {
                precondition(pair.0.key != pair.1.key, "duplicate map key")
            }
            encodeHead(major: 5, value: UInt64(items.count), into: &out)
            for item in items {
                out.append(item.key)
                out.append(item.value)
            }
        }
    }

    private static func encodeHead(major: UInt8, value: UInt64, into out: inout Data) {
        let majorBits = major << 5
        if value < 24 {
            out.append(majorBits | UInt8(value))
        } else if value < 0x100 {
            out.append(majorBits | 24)
            out.append(UInt8(value))
        } else if value < 0x1_0000 {
            out.append(majorBits | 25)
            out.append(UInt8((value >> 8) & 0xFF))
            out.append(UInt8(value & 0xFF))
        } else if value < 0x1_0000_0000 {
            out.append(majorBits | 26)
            for shift in [24, 16, 8, 0] {
                out.append(UInt8((value >> shift) & 0xFF))
            }
        } else {
            out.append(majorBits | 27)
            for shift in [56, 48, 40, 32, 24, 16, 8, 0] {
                out.append(UInt8((value >> shift) & 0xFF))
            }
        }
    }

    // MARK: - Decode

    private static func decodeItem(_ data: Data, offset: inout Int, depth: Int) throws -> CBORValue {
        guard offset < data.count else {
            throw CBORError("truncated")
        }
        let initial = data[offset]
        offset += 1
        let major = initial >> 5
        let info = initial & 0x1F

        if major == 7 {
            switch info {
            case 20: return .bool(false)
            case 21: return .bool(true)
            case 22: return .null
            default:
                throw CBORError("floats and other simple values are not used")
            }
        }

        let n = try readLength(data, offset: &offset, info: info)

        if major == 0 { return .unsigned(n) }
        if major == 1 {
            // value = -1 - n. Require it fits in Int64 for this kit.
            if n > UInt64(Int64.max) {
                throw CBORError("negative integer out of range")
            }
            let value = -1 - Int64(n)
            return .negative(value)
        }

        // Every byte, and every item of a list or a map, takes at least one of the bytes left: a longer
        // length is refused before anything is made of it.
        guard n <= UInt64(data.count - offset) else {
            throw CBORError("truncated")
        }
        let count = Int(n)
        if major == 4 || major == 5, depth >= maxDepth {
            throw CBORError("nested too deeply")
        }

        switch major {
        case 2:
            let slice = data.subdata(in: offset..<(offset + count))
            offset += count
            return .bytes(slice)
        case 3:
            let slice = data.subdata(in: offset..<(offset + count))
            offset += count
            guard let string = String(data: slice, encoding: .utf8) else {
                throw CBORError("text is not UTF-8")
            }
            return .text(string)
        case 4:
            var items: [CBORValue] = []
            items.reserveCapacity(count)
            for _ in 0..<count {
                items.append(try decodeItem(data, offset: &offset, depth: depth + 1))
            }
            return .array(items)
        case 5:
            var map: [CBORValue: CBORValue] = [:]
            var previousKeyBytes: Data?
            for _ in 0..<count {
                let keyStart = offset
                let key = try decodeItem(data, offset: &offset, depth: depth + 1)
                let keyBytes = data.subdata(in: keyStart..<offset)
                if let previous = previousKeyBytes, keyBytes <= previous {
                    throw CBORError("map keys out of order, or repeated")
                }
                previousKeyBytes = keyBytes
                switch key {
                case .unsigned, .text:
                    break
                default:
                    throw CBORError("map keys are integers or text")
                }
                let value = try decodeItem(data, offset: &offset, depth: depth + 1)
                map[key] = value
            }
            return .map(map)
        default:
            throw CBORError("tags are not used")
        }
    }

    private static func readLength(_ data: Data, offset: inout Int, info: UInt8) throws -> UInt64 {
        if info < 24 {
            return UInt64(info)
        }
        let size: Int
        switch info {
        case 24: size = 1
        case 25: size = 2
        case 26: size = 4
        case 27: size = 8
        default:
            throw CBORError("indefinite length or reserved value")
        }
        guard offset + size <= data.count else {
            throw CBORError("truncated")
        }
        var n: UInt64 = 0
        for i in 0..<size {
            n = (n << 8) | UInt64(data[offset + i])
        }
        offset += size
        // Shortest form: the head info for this n must be `info`.
        let expectedInfo = shortestInfo(for: n)
        if expectedInfo != info {
            throw CBORError("a length or integer not in its shortest form")
        }
        return n
    }

    private static func shortestInfo(for n: UInt64) -> UInt8 {
        if n < 24 { return UInt8(n) }
        if n < 0x100 { return 24 }
        if n < 0x1_0000 { return 25 }
        if n < 0x1_0000_0000 { return 26 }
        return 27
    }
}

private extension Data {
    static func <= (lhs: Data, rhs: Data) -> Bool {
        let count = Swift.min(lhs.count, rhs.count)
        for i in 0..<count {
            let a = lhs[lhs.startIndex + i]
            let b = rhs[rhs.startIndex + i]
            if a < b { return true }
            if a > b { return false }
        }
        return lhs.count <= rhs.count
    }
}
