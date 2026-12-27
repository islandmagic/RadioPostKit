// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A JSON value (RP-0 §4.2) that keeps what RPMI cares about: an integer is not a float, and a
/// boolean is not a number (RP-4 §2: an `id` is a string or an integer).
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: - Reading members

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    /// An integer as written: `1.0` is a float, not an integer, and out of RP-4 §2's range.
    public var intValue: Int? {
        if case .int(let value) = self,
           abs(value) <= Self.maximumRP4Integer,
           let int = Int(exactly: value) { int } else { nil }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// Any number.
    public var doubleValue: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    // MARK: - Conveniences for building

    public static func integer(_ value: Int) -> JSONValue {
        .int(Int64(value))
    }

    public static func strings(_ values: [String]) -> JSONValue {
        .array(values.map(JSONValue.string))
    }

    public static func integers(_ values: [Int]) -> JSONValue {
        .array(values.map(JSONValue.integer))
    }

    /// The value without the members named in `names`, at every depth: how a test leaves out the
    /// `text` that is for people (rpmi-lines.json, rpmi-conversations.json).
    public func removing(members names: Set<String>) -> JSONValue {
        switch self {
        case .object(let members):
            .object(members.filter { !names.contains($0.key) }.mapValues { $0.removing(members: names) })
        case .array(let items):
            .array(items.map { $0.removing(members: names) })
        default:
            self
        }
    }
}

// MARK: - Parsing

/// Why a line is not JSON.
public struct JSONParseError: Error, Sendable, Equatable {
    public let offset: Int
    public let reason: String
    /// True when the text is JSON but fails I-JSON (RFC 7493), as RP-4 §2 requires.
    public let isIJsonViolation: Bool
}

extension JSONValue {
    /// The largest integer RP-4 §2 accepts: I-JSON's exact range (RFC 7493 §2.2).
    public static let maximumRP4Integer: Int64 = (1 << 53) - 1
}

extension JSONValue {
    /// The deepest nesting accepted: RPMI's messages are flat, and a bound keeps hostile input from
    /// exhausting the stack.
    public static let maximumDepth = 32

    /// Parses one JSON text (RFC 8259): the whole of `text`, with only whitespace around it.
    public init(parsing text: String) throws(JSONParseError) {
        var parser = Parser(bytes: Array(text.utf8))
        self = try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        var position = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func document() throws(JSONParseError) -> JSONValue {
            let value = try value(depth: 0)
            skipSpace()
            guard position == bytes.count else { throw fail("text after the value") }
            return value
        }

        func fail(_ reason: String, iJson: Bool = false) -> JSONParseError {
            JSONParseError(offset: position, reason: reason, isIJsonViolation: iJson)
        }

        mutating func skipSpace() {
            while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) {
                position += 1
            }
        }

        mutating func value(depth: Int) throws(JSONParseError) -> JSONValue {
            guard depth <= JSONValue.maximumDepth else { throw fail("nested too deep") }
            skipSpace()
            guard position < bytes.count else { throw fail("no value") }
            switch bytes[position] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return try number()
            }
        }

        mutating func literal(_ word: StaticString) throws(JSONParseError) {
            let expected = Array(word.description.utf8)
            guard bytes.count - position >= expected.count,
                  Array(bytes[position..<position + expected.count]) == expected
            else { throw fail("not a JSON literal") }
            position += expected.count
        }

        mutating func object(depth: Int) throws(JSONParseError) -> JSONValue {
            position += 1
            var members: [String: JSONValue] = [:]
            skipSpace()
            if peek() == UInt8(ascii: "}") {
                position += 1
                return .object(members)
            }
            while true {
                skipSpace()
                guard peek() == UInt8(ascii: "\"") else { throw fail("a member name is a string") }
                let name = try string()
                skipSpace()
                guard peek() == UInt8(ascii: ":") else { throw fail("no `:` after a member name") }
                position += 1
                guard members[name] == nil else { throw fail("a member named twice", iJson: true) }
                members[name] = try value(depth: depth + 1)
                skipSpace()
                switch peek() {
                case UInt8(ascii: ","): position += 1
                case UInt8(ascii: "}"):
                    position += 1
                    return .object(members)
                default: throw fail("neither `,` nor `}`")
                }
            }
        }

        mutating func array(depth: Int) throws(JSONParseError) -> JSONValue {
            position += 1
            var items: [JSONValue] = []
            skipSpace()
            if peek() == UInt8(ascii: "]") {
                position += 1
                return .array(items)
            }
            while true {
                items.append(try value(depth: depth + 1))
                skipSpace()
                switch peek() {
                case UInt8(ascii: ","): position += 1
                case UInt8(ascii: "]"):
                    position += 1
                    return .array(items)
                default: throw fail("neither `,` nor `]`")
                }
            }
        }

        func peek() -> UInt8? {
            position < bytes.count ? bytes[position] : nil
        }

        mutating func string() throws(JSONParseError) -> String {
            position += 1
            var scalars = String.UnicodeScalarView()
            var raw: [UInt8] = []
            func flush(_ scalars: inout String.UnicodeScalarView, _ raw: inout [UInt8]) {
                scalars.append(contentsOf: String(decoding: raw, as: UTF8.self).unicodeScalars)
                raw.removeAll(keepingCapacity: true)
            }
            while position < bytes.count {
                let byte = bytes[position]
                position += 1
                switch byte {
                case UInt8(ascii: "\""):
                    flush(&scalars, &raw)
                    return String(scalars)
                case UInt8(ascii: "\\"):
                    flush(&scalars, &raw)
                    scalars.append(try escape())
                case 0..<0x20:
                    throw fail("a control character in a string")
                default:
                    raw.append(byte)
                }
            }
            throw fail("a string without its end")
        }

        mutating func escape() throws(JSONParseError) -> Unicode.Scalar {
            guard let byte = peek() else { throw fail("an escape without its character") }
            position += 1
            switch byte {
            case UInt8(ascii: "\""): return "\""
            case UInt8(ascii: "\\"): return "\\"
            case UInt8(ascii: "/"): return "/"
            case UInt8(ascii: "b"): return "\u{08}"
            case UInt8(ascii: "f"): return "\u{0C}"
            case UInt8(ascii: "n"): return "\n"
            case UInt8(ascii: "r"): return "\r"
            case UInt8(ascii: "t"): return "\t"
            case UInt8(ascii: "u"): return try unicodeEscape()
            default: throw fail("not an escape")
            }
        }

        mutating func unicodeEscape() throws(JSONParseError) -> Unicode.Scalar {
            let first = try hexQuad()
            if (0xD800...0xDBFF).contains(first) {
                // A high surrogate must be followed by `\u` and a low surrogate (I-JSON §2.1).
                guard peek() == UInt8(ascii: "\\"), position + 1 < bytes.count,
                      bytes[position + 1] == UInt8(ascii: "u")
                else { throw fail("a lone surrogate", iJson: true) }
                let saved = position
                position += 2
                let second = try hexQuad()
                guard (0xDC00...0xDFFF).contains(second) else {
                    position = saved
                    throw fail("a lone surrogate", iJson: true)
                }
                let combined = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
                guard let scalar = Unicode.Scalar(combined) else { throw fail("not a Unicode scalar") }
                return scalar
            }
            if (0xDC00...0xDFFF).contains(first) {
                throw fail("a lone surrogate", iJson: true)
            }
            guard let scalar = Unicode.Scalar(first) else { throw fail("not a Unicode scalar") }
            return scalar
        }

        mutating func hexQuad() throws(JSONParseError) -> UInt32 {
            guard bytes.count - position >= 4,
                  let value = UInt32(String(decoding: bytes[position..<position + 4], as: UTF8.self), radix: 16)
            else { throw fail("not four hex digits") }
            position += 4
            return value
        }

        mutating func number() throws(JSONParseError) -> JSONValue {
            let start = position
            if peek() == UInt8(ascii: "-") { position += 1 }
            guard let lead = peek(), isDigit(lead) else { throw fail("not a JSON value") }
            if lead == UInt8(ascii: "0") {
                position += 1
            } else {
                skipDigits()
            }
            var isInteger = true
            if peek() == UInt8(ascii: ".") {
                isInteger = false
                position += 1
                guard let next = peek(), isDigit(next) else { throw fail("no digits after `.`") }
                skipDigits()
            }
            if let marker = peek(), marker == UInt8(ascii: "e") || marker == UInt8(ascii: "E") {
                isInteger = false
                position += 1
                if let sign = peek(), sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") { position += 1 }
                guard let next = peek(), isDigit(next) else { throw fail("no digits in the exponent") }
                skipDigits()
            }
            let text = String(decoding: bytes[start..<position], as: UTF8.self)
            if isInteger, let integer = Int64(text) { return .int(integer) }
            guard let double = Double(text), double.isFinite else { throw fail("a number out of range", iJson: true) }
            return .double(double)
        }

        func isDigit(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }

        mutating func skipDigits() {
            while let byte = peek(), isDigit(byte) { position += 1 }
        }
    }
}

// MARK: - Serialising

extension JSONValue {
    /// The value as compact JSON text. Object members come in name order, the names in `leading`
    /// first, so that a message reads `op`, `id`, then the rest (any spelling is as good, RP-4 §2).
    public func serialized(leading: [String] = []) -> String {
        var text = ""
        write(to: &text, leading: leading)
        return text
    }

    private func write(to text: inout String, leading: [String]) {
        switch self {
        case .null: text += "null"
        case .bool(let value): text += value ? "true" : "false"
        case .int(let value): text += String(value)
        case .double(let value): text += value.isFinite ? String(value) : "null"
        case .string(let value): Self.write(string: value, to: &text)
        case .array(let items):
            text += "["
            for (index, item) in items.enumerated() {
                if index > 0 { text += "," }
                item.write(to: &text, leading: [])
            }
            text += "]"
        case .object(let members):
            let first = leading.filter { members[$0] != nil }
            let rest = members.keys.filter { !first.contains($0) }.sorted()
            text += "{"
            for (index, name) in (first + rest).enumerated() {
                if index > 0 { text += "," }
                Self.write(string: name, to: &text)
                text += ":"
                members[name]?.write(to: &text, leading: [])
            }
            text += "}"
        }
    }

    private static func write(string value: String, to text: inout String) {
        text += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case "\u{00}"..<"\u{20}": text += String(format: "\\u%04x", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        text += "\""
    }
}
