// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A post office public key, optionally with a validity period from its info document (RP-1 §7.2).
public struct PostOfficeKey: Sendable, Hashable {
    public let publicKey: Data
    /// Valid from, when the info document lists this key; absent for a key known only from DNS.
    public let notBefore: UInt64?
    /// Valid until (not at), when listed in the info document; absent for a DNS-only key.
    public let notAfter: UInt64?

    /// A key known only from DNS has no validity period and is taken as valid (RP-1 §5 step 3).
    public init(publicKey: Data) {
        self.publicKey = publicKey
        self.notBefore = nil
        self.notAfter = nil
    }

    /// A key known only from DNS has no validity period and is taken as valid (RP-1 §5 step 3).
    public static func knownOnlyFromDNS(publicKey: Data) -> PostOfficeKey {
        PostOfficeKey(publicKey: publicKey)
    }

    public init(publicKey: Data, notBefore: UInt64, notAfter: UInt64) {
        self.publicKey = publicKey
        self.notBefore = notBefore
        self.notAfter = notAfter
    }

    public var keyID: KeyID {
        KeyID.of(publicKey: publicKey)
    }

    /// Whether the key is in its validity period at `issued` (RP-1 §5 step 3).
    public func isValid(atIssued issued: UInt64) -> Bool {
        guard let notBefore, let notAfter else {
            return true
        }
        return notBefore <= issued && issued < notAfter
    }
}

/// Known post offices and their keys for credential verification (RP-1 §5, §7).
public struct PostOfficeKeyStore: Sendable {
    public var keysByDomain: [String: [PostOfficeKey]]

    public init(keysByDomain: [String: [PostOfficeKey]] = [:]) {
        self.keysByDomain = keysByDomain
    }

    public mutating func add(domain: String, key: PostOfficeKey) {
        keysByDomain[domain, default: []].append(key)
    }

    public func keys(for domain: String) -> [PostOfficeKey] {
        keysByDomain[domain.lowercased()] ?? []
    }
}

/// Revocation list contents used by a verifier (RP-1 §5 step 5, §8).
public struct RevocationSet: Sendable, Hashable {
    public var serials: Set<UInt64>
    public var keyIDs: Set<KeyID>

    public init(serials: Set<UInt64> = [], keyIDs: Set<KeyID> = []) {
        self.serials = serials
        self.keyIDs = keyIDs
    }
}

public struct RevocationStore: Sendable {
    public var byDomain: [String: RevocationSet]

    public init(byDomain: [String: RevocationSet] = [:]) {
        self.byDomain = byDomain
    }

    public func set(for domain: String) -> RevocationSet {
        byDomain[domain.lowercased()] ?? RevocationSet()
    }
}
