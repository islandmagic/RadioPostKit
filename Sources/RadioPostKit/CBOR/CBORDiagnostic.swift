// SPDX-License-Identifier: MIT OR Apache-2.0

extension CBORValue {
    /// The value in CBOR diagnostic notation (RFC 8949 §8) as RP-2 §8.4 writes it: `[1, -2]`,
    /// `{1: "a", 2: true}`, map keys in their encoded order, text in double quotes with `\`, `"`
    /// and line breaks escaped.
    public var diagnosticNotation: String {
        switch self {
        case .unsigned(let number): return String(number)
        case .negative(let number): return String(number)
        case .bytes(let bytes): return "h'\(bytes.lowercaseHex)'"
        case .text(let text): return Self.quoted(text)
        case .array(let items): return "[\(items.map(\.diagnosticNotation).joined(separator: ", "))]"
        case .map(let map):
            let entries = map
                .map { (key: $0.key, encoded: CBOR.encode($0.key), value: $0.value) }
                .sorted { $0.encoded.lexicographicallyPrecedes($1.encoded) }
                .map { "\($0.key.diagnosticNotation): \($0.value.diagnosticNotation)" }
            return "{\(entries.joined(separator: ", "))}"
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return "null"
        }
    }

    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
