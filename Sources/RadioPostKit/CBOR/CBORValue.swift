// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A CBOR value in RadioPost's subset (RP-0 §4.1): unsigned and negative integers,
/// byte strings, text, arrays, maps, true, false and null. No floats, no tags.
public enum CBORValue: Hashable, Sendable {
    /// Unsigned integer (major type 0).
    case unsigned(UInt64)
    /// Negative integer as the Swift value (must be < 0). Encoded as major type 1.
    case negative(Int64)
    case bytes(Data)
    case text(String)
    case array([CBORValue])
    case map([CBORValue: CBORValue])
    case bool(Bool)
    case null

    /// Convenience for a signed integer that fits in `Int`.
    public static func int(_ value: Int) -> CBORValue {
        if value >= 0 {
            return .unsigned(UInt64(value))
        }
        return .negative(Int64(value))
    }

    public static func bytes(_ bytes: [UInt8]) -> CBORValue {
        .bytes(Data(bytes))
    }

    /// The Swift integer when this is an integer that fits in `Int`.
    public var integer: Int? {
        switch self {
        case .unsigned(let n):
            guard n <= UInt64(Int.max) else { return nil }
            return Int(n)
        case .negative(let n):
            return Int(n)
        default:
            return nil
        }
    }

    public var uint: UInt64? {
        if case .unsigned(let n) = self { return n }
        return nil
    }

    public var dataValue: Data? {
        if case .bytes(let d) = self { return d }
        return nil
    }

    public var stringValue: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var arrayValue: [CBORValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var mapValue: [CBORValue: CBORValue]? {
        if case .map(let m) = self { return m }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Look up an unsigned-integer key in a map (RP-0 §4.1 small integer keys).
    public func mapValue(forKey key: UInt64) -> CBORValue? {
        guard case .map(let m) = self else { return nil }
        return m[.unsigned(key)]
    }

    public subscript(key: UInt64) -> CBORValue? {
        mapValue(forKey: key)
    }
}

extension CBORValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) {
        self = .int(value)
    }
}

extension CBORValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self = .text(value)
    }
}

extension CBORValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension CBORValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) {
        self = .null
    }
}

extension CBORValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: CBORValue...) {
        self = .array(elements)
    }
}

extension CBORValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (CBORValue, CBORValue)...) {
        var map: [CBORValue: CBORValue] = [:]
        for (k, v) in elements {
            map[k] = v
        }
        self = .map(map)
    }
}
