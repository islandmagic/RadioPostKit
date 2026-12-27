// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import CryptoKit

/// A message content ID: the first 12 bytes of SHA-256 of the canonical encoding (RP-0 §6.3, RP-2 §3).
///
/// In text: lowercase base32 (RFC 4648 alphabet, no padding), 20 characters.
/// The last character's unused 4 bits must be zero, so each ID has one text.
public struct ContentID: Hashable, Sendable, CustomStringConvertible {
    public static let byteCount = 12
    public static let textCount = 20

    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    public init?(hex: String) {
        guard let data = Data(hexString: hex), data.count == Self.byteCount else { return nil }
        self.bytes = data
    }

    /// Parse a content ID from its base32 text (RP-0 §6.3).
    public init?(text: String) {
        guard let data = Self.decodeBase32(text) else { return nil }
        self.bytes = data
    }

    /// SHA-256 truncated to 12 bytes.
    public static func of(canonicalEncoding data: Data) -> ContentID {
        let digest = SHA256.hash(data: data)
        let bytes = Data(digest.prefix(Self.byteCount))
        return ContentID(bytes: bytes)!
    }

    public var text: String {
        Self.encodeBase32(bytes)
    }

    public var description: String { text }

    /// First 6 characters for display (RP-0 §6.3, RP-2 §6).
    public var shortText: String {
        String(text.prefix(6))
    }

    // MARK: - Base32 (RFC 4648, lowercase, no padding)

    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")

    private static func encodeBase32(_ data: Data) -> String {
        var result = ""
        result.reserveCapacity(textCount)
        var buffer: UInt64 = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt64(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                let index = Int((buffer >> bits) & 0x1F)
                result.append(alphabet[index])
            }
        }
        if bits > 0 {
            let index = Int((buffer << (5 - bits)) & 0x1F)
            result.append(alphabet[index])
        }
        return result
    }

    private static func decodeBase32(_ text: String) -> Data? {
        guard text.count == textCount else { return nil }
        guard text == text.lowercased() else { return nil }
        guard !text.contains("=") else { return nil }

        var values: [UInt8] = []
        values.reserveCapacity(text.count)
        for ch in text {
            guard let idx = alphabet.firstIndex(of: ch) else { return nil }
            values.append(UInt8(idx))
        }

        var out = Data()
        out.reserveCapacity(byteCount)
        var buffer: UInt64 = 0
        var bits = 0
        for value in values {
            buffer = (buffer << 5) | UInt64(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        // Unused low bits of the last character must be zero (RP-0 §6.3).
        if bits > 0 {
            let mask = (UInt64(1) << bits) - 1
            if buffer & mask != 0 {
                return nil
            }
        }
        guard out.count == byteCount else { return nil }
        return out
    }
}
