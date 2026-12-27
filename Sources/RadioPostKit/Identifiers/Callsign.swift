// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A callsign as RP-0 §6.1 defines it.
///
/// ```
/// callsign = [prefix "/"] base ["/" suffix] ["-" ssid]
/// ```
///
/// Stored and compared in uppercase. The **base** is the callsign without SSID,
/// prefix and suffix: of three `/`-separated parts once the SSID is off, the middle
/// one; of two, the longer, or of equal length the last (RP-0 §6.1).
public struct Callsign: Hashable, Sendable, CustomStringConvertible {
    public let raw: String

    public init?(_ string: String) {
        let upper = string.uppercased()
        guard Self.isValid(upper) else { return nil }
        self.raw = upper
    }

    /// Accepts an already-validated uppercase callsign from a decoded credential or PDU.
    public init(unchecked uppercase: String) {
        self.raw = uppercase.uppercased()
    }

    public var description: String { raw }

    /// The base callsign (RP-0 §6.1).
    public var base: String {
        Self.base(of: raw)
    }

    public static func base(of callsign: String) -> String {
        let upper = callsign.uppercased()
        let withoutSSID: String
        if let dash = upper.lastIndex(of: "-"),
           dash < upper.endIndex,
           upper[upper.index(after: dash)...].allSatisfy(\.isNumber) {
            withoutSSID = String(upper[..<dash])
        } else {
            withoutSSID = upper
        }
        let parts = withoutSSID.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 {
            return parts[1]
        }
        // Of two (or one): the longer, or of equal length the last (RP-0 §6.1).
        guard let longest = parts.map(\.count).max() else { return withoutSSID }
        return parts.last(where: { $0.count == longest }) ?? withoutSSID
    }

    public static func basesEqual(_ a: String, _ b: String) -> Bool {
        base(of: a) == base(of: b)
    }

    private static func isValid(_ upper: String) -> Bool {
        guard !upper.isEmpty, upper.count <= 20 else { return false }
        // Rough shape check: letters, digits, /, - only.
        return upper.unicodeScalars.allSatisfy { scalar in
            CharacterSet.uppercaseLetters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || scalar == UnicodeScalar(47) // /
                || scalar == UnicodeScalar(45) // -
        }
    }
}
