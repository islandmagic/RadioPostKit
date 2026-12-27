// SPDX-License-Identifier: MIT OR Apache-2.0

/// Strict CBOR decoding failure (RP-0 §4.1): the bytes decode as CBOR but are not
/// in RadioPost's deterministic subset, or are truncated / invalid UTF-8.
public struct CBORError: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String { reason }
}
