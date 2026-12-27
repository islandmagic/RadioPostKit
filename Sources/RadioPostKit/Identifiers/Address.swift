// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-0 §6.2: when two addresses are one. Both parts compare without regard to the case of ASCII
/// letters: the domain as DNS compares names (RFC 4343), and the local part because RadioPost's
/// post offices treat accounts so. Nothing else is folded.
public enum Address: Sendable {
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
