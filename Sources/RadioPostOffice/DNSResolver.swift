// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// Looks up TXT records. Injected so a host can supply DNSSEC validation when it has one (RP-1 §7.1).
/// The SHOULD to use DNSSEC binds only a verifier that validates it; the default and
/// ``SystemDNSTXTResolver`` do not, and are conformant (docs/SPEC_NOTES.md).
public protocol DNSTXTResolver: Sendable {
    /// The text of each TXT record at `name`.
    func txtRecords(for name: String) async throws -> [String]
}

public enum DNSResolverError: Error, Sendable, Hashable {
    /// This resolver looks nothing up.
    case unavailable
    /// The platform DNS query failed (`dnssd` error code on Darwin).
    case queryFailed(code: Int32)
}

/// The default: no lookups. A host that wants DNS supplies a resolver, or a `StaticDNSResolver` of
/// records it holds.
public struct UnavailableDNSResolver: DNSTXTResolver {
    public init() {}

    public func txtRecords(for name: String) async throws -> [String] {
        throw DNSResolverError.unavailable
    }
}

/// Records held in memory, by name (lowercase), for tests and for post offices a host reaches at a
/// URL its operator gave (RP-1 §7.3).
public struct StaticDNSResolver: DNSTXTResolver {
    public var records: [String: [String]]

    public init(records: [String: [String]]) {
        self.records = records
    }

    public func txtRecords(for name: String) async throws -> [String] {
        records[name.lowercased()] ?? []
    }
}

/// What a domain's `_radiopost` records say (RP-1 §7.1).
public struct PostOfficeDNSRecords: Sendable, Hashable {
    /// The base URL of the API, when there is one valid `t=api` record.
    public var api: String?
    /// The keys in DNS, by key ID in hex, as `JWS.verify` takes them.
    public var keys: [String: Data]
}

/// Finds a post office through DNS (RP-1 §7.1).
public struct PostOfficeLookup: Sendable {
    public static let recordLabel = "_radiopost."

    private let resolver: any DNSTXTResolver

    public init(resolver: any DNSTXTResolver = UnavailableDNSResolver()) {
        self.resolver = resolver
    }

    /// Reads the records at `_radiopost.<domain>`, ignoring each that RP-1 §7.1 says to ignore.
    /// The same API `url` twice is one record; two different URLs leave the API unknown (RP-1 §7.1).
    public func records(for domain: String) async throws -> PostOfficeDNSRecords {
        let texts = try await resolver.txtRecords(for: Self.recordLabel + domain.lowercased())
        var keys: [String: Data] = [:]
        for text in texts {
            if case .key(let kid, let publicKey) = RadiopostTXTRecord.parse(text) {
                keys[kid.hex] = publicKey
            }
        }
        return PostOfficeDNSRecords(api: RadiopostTXTRecord.api(of: texts), keys: keys)
    }

    /// The client for a domain, and its keys in DNS; `unknown-post-office` when it has no API record.
    public func office(
        for domain: String,
        transport: (any HTTPTransport)? = nil
    ) async throws -> (client: OfficeClient, dnsKeys: [String: Data]) {
        let found = try await records(for: domain)
        guard let api = found.api else { throw OfficeError.document(.unknownPostOffice) }
        return (OfficeClient(baseURL: api, transport: transport), found.keys)
    }
}
