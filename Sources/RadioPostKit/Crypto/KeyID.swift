// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import CryptoKit

/// A key's ID: the first 4 bytes of SHA-256 of its 32-byte public key (RP-0 §5).
/// Written as 8 lowercase hexadecimal digits in text.
public struct KeyID: Hashable, Sendable, CustomStringConvertible {
    public static let byteCount = 4

    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    public init?(hex: String) {
        guard hex.count == 8, let data = Data(hexString: hex), data.count == Self.byteCount else {
            return nil
        }
        self.bytes = data
    }

    public static func of(publicKey: Data) -> KeyID {
        precondition(publicKey.count == 32)
        let digest = SHA256.hash(data: publicKey)
        return KeyID(bytes: Data(digest.prefix(byteCount)))!
    }

    public var hex: String { bytes.lowercaseHex }

    public var description: String { hex }
}
