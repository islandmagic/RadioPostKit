// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-0 §6.2: when two addresses are one. Both parts compare without regard to the case of ASCII
/// letters: the domain as DNS compares names (RFC 4343), and the local part because RadioPost's
/// post offices treat accounts so. Nothing else is folded.
///
/// A sender writes an address in lowercase, both parts. Lowercase one with `lowercased(_:)` where
/// it enters the program (typed, imported), before it is stored, signed or sent. An address that
/// was received stays as it came: it is part of what was signed and hashed.
public enum Address: Sendable {
    /// `address` as a sender writes it (RP-0 §6.2): ASCII `A`–`Z` in lowercase, every other
    /// character unchanged. `String.lowercased()` also folds letters outside ASCII, which would
    /// make another address. Not a check: what is not an address comes back lowercased all the same.
    public static func lowercased(_ address: String) -> String {
        String(decoding: address.utf8.map(foldASCIILetter), as: UTF8.self)
    }

    /// Whether `a` and `b` are the same address (RP-0 §6.2).
    public static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8, by: asciiLettersEqual)
    }

    /// Whether `address` is among `addresses` (RP-0 §6.2): for "addressed to" (RP-3 §10, RP-5 §6.6).
    public static func among(_ address: String, in addresses: [String]) -> Bool {
        addresses.contains { same($0, address) }
    }

    /// ASCII `A`–`Z` and `a`–`z` match each other; every other byte matches only itself.
    private static func asciiLettersEqual(_ left: UInt8, _ right: UInt8) -> Bool {
        foldASCIILetter(left) == foldASCIILetter(right)
    }

    private static func foldASCIILetter(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte &+ 32 : byte
    }
}
