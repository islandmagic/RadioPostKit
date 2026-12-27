// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A post office public key as a document lists it (RP-5 §4.1, §4.3). The validity period is in the
/// info document; a `/post-offices` entry may leave it out.
public struct PublishedKey: Sendable, Hashable {
    public var publicKey: Data
    public var notBefore: UInt64?
    public var notAfter: UInt64?

    public var keyID: KeyID { KeyID.of(publicKey: publicKey) }

    /// The key as the credential check uses it, when its period is known.
    public var postOfficeKey: PostOfficeKey? {
        guard let notBefore, let notAfter else { return nil }
        return PostOfficeKey(publicKey: publicKey, notBefore: notBefore, notAfter: notAfter)
    }

    /// Reads one `{"kid", "public", ...}` entry; `nil` for one whose `kid` is not its key's ID,
    /// which RP-1 §7.2 does not accept.
    public init?(_ entry: JSONValue) {
        guard let kid = entry["kid"]?.string,
              let text = entry["public"]?.string,
              let key = JWS.base64URLDecode(text),
              key.count == Ed25519.publicKeyCount,
              KeyID.of(publicKey: key).hex == kid
        else {
            return nil
        }
        self.publicKey = key
        self.notBefore = entry["not_before"]?.uint
        self.notAfter = entry["not_after"]?.uint
    }
}

/// Whether a post office lets in only its own gateways (RP-5 §4.1, §2).
public enum GatewayPolicy: String, Sendable, Hashable {
    /// Gateways credentialed by any post office it knows.
    case any
    /// Only its own list (§4.4).
    case listed
}

/// `GET /info` (RP-5 §4.1).
public struct InfoDocument: Sendable, Hashable {
    public var version: UInt64
    public var domains: [String]
    public var operatorCallsign: String
    public var contact: String?
    public var country: String?
    public var keys: [PublishedKey]
    public var maxAirBytes: UInt64?
    public var maxEmailBytes: UInt64?
    public var gateways: GatewayPolicy
    /// `applications` was `open` (RP-5 §6.7).
    public var takesApplications: Bool
    /// `approval` was `automatic`: every application is approved as it arrives (RP-5 §6.7).
    public var approvesAutomatically: Bool
    /// `device_grants` was `true`: a device may enroll with a grant (RP-5 §6.10).
    public var takesDeviceGrants: Bool
    public var updated: UInt64?

    /// Reads a verified payload; `malformed` when it is not this document.
    public init(_ value: JSONValue) throws {
        guard let version = value["version"]?.uint,
              let domains = value["domains"]?.strings,
              let operatorCallsign = value["operator"]?.string,
              let keys = value["keys"]?.array
        else {
            throw OfficeError.document(.malformed)
        }
        self.version = version
        self.domains = domains
        self.operatorCallsign = operatorCallsign
        self.contact = value["contact"]?.string
        self.country = value["country"]?.string
        self.keys = keys.compactMap(PublishedKey.init)
        self.maxAirBytes = value["limits"]?["max_air_bytes"]?.uint
        self.maxEmailBytes = value["limits"]?["max_email_bytes"]?.uint
        // An absent or unknown value is the default, `any` (RP-5 §4.1).
        self.gateways = value["gateways"]?.string.flatMap(GatewayPolicy.init(rawValue:)) ?? .any
        self.takesApplications = value["applications"]?.string == "open"
        self.approvesAutomatically = value["approval"]?.string == "automatic"
        self.takesDeviceGrants = value["device_grants"]?.bool ?? false
        self.updated = value["updated"]?.uint
    }
}

/// `GET /revocations` (RP-1 §8, RP-5 §4.2).
public struct RevocationList: Sendable, Hashable {
    public var issued: UInt64
    /// When the list will next be updated: fetch it again by then (RP-1 §8).
    public var next: UInt64?
    public var serials: Set<UInt64>
    public var keyIDs: Set<KeyID>

    /// What a credential check takes (RP-1 §5 step 5).
    public var revocations: RevocationSet {
        RevocationSet(serials: serials, keyIDs: keyIDs)
    }

    public init(_ value: JSONValue) throws {
        guard let issued = value["issued"]?.uint,
              let serials = value["serials"]?.array,
              let kids = value["kids"]?.array
        else {
            throw OfficeError.document(.malformed)
        }
        let numbers = serials.compactMap(\.uint)
        let keyIDs = kids.compactMap { $0.string.flatMap { KeyID(hex: $0) } }
        guard numbers.count == serials.count, keyIDs.count == kids.count else {
            throw OfficeError.document(.malformed)
        }
        self.issued = issued
        self.next = value["next"]?.uint
        self.serials = Set(numbers)
        self.keyIDs = Set(keyIDs)
    }
}

/// One entry of `GET /post-offices` (RP-5 §4.3): a domain, its API and its keys.
public struct PostOfficeEntry: Sendable, Hashable {
    public var domain: String
    public var api: String
    public var keys: [PublishedKey]

    public init?(_ value: JSONValue) {
        guard let domain = value["domain"]?.string,
              let api = value["api"]?.string,
              let keys = value["keys"]?.array
        else {
            return nil
        }
        self.domain = domain
        self.api = api
        self.keys = keys.compactMap(PublishedKey.init)
    }

    /// The keys by key ID in hex, as `JWS.verify` takes them.
    var keysByID: [String: Data] {
        Dictionary(keys.map { ($0.keyID.hex, $0.publicKey) }, uniquingKeysWith: { first, _ in first })
    }
}

/// `GET /post-offices` (RP-5 §4.3).
public struct PostOfficeList: Sendable, Hashable {
    public var issued: UInt64
    public var entries: [PostOfficeEntry]

    public init(issued: UInt64, entries: [PostOfficeEntry]) {
        self.issued = issued
        self.entries = entries
    }

    public init(_ value: JSONValue) throws {
        guard let issued = value["issued"]?.uint, let entries = value["post_offices"]?.array else {
            throw OfficeError.document(.malformed)
        }
        self.issued = issued
        self.entries = entries.compactMap(PostOfficeEntry.init)
    }
}

/// The four documents of a post office, verified (RP-5 §4).
public struct PostOfficeDocuments: Sendable, Hashable {
    public var info: InfoDocument
    public var revocations: RevocationList
    public var postOffices: PostOfficeList
    public var gateways: GatewayList
    /// The info document as served: the keys it adds are checked against it (RP-1 §7.2).
    public var infoJWS: String
    /// The keys the other three were checked with: DNS's, and those the info document adds.
    public var acceptedKeys: [String: Data]
}

/// A signed document checked as RP-1 §7.2 says (RP-5 §4).
public enum SignedDocument {
    /// The payload of `jws`, signed by a key in DNS (`dnsKeys`, by key ID in hex) or by one an info
    /// document signed by a key in DNS lists. `infoJWS` is that info document, when held. Throws
    /// `OfficeError.document` with `malformed` or `signature-invalid` (vectors/jws.json).
    public static func verify(_ jws: String, dnsKeys: [String: Data], infoJWS: String?) throws -> JSONValue {
        try payload(of: jws, keys: JWS.acceptedKeys(dns: dnsKeys, infoJWS: infoJWS))
    }

    /// The payload of a JWS signed by one of `keys` (RP-0 §5): `malformed` or `signature-invalid`.
    static func payload(of jws: String, keys: [String: Data]) throws -> JSONValue {
        switch JWS.verify(jws, keys: keys) {
        case .ok(let payload):
            guard let value = JSONValue.parse(payload) else { throw OfficeError.document(.malformed) }
            return value
        case .malformed:
            throw OfficeError.document(.malformed)
        case .signatureInvalid:
            throw OfficeError.document(.signatureInvalid)
        }
    }
}

extension OfficeClient {
    public static let infoPath = "/info"
    public static let revocationsPath = "/revocations"
    public static let postOfficesPath = "/post-offices"
    public static let gatewaysPath = "/gateways"

    /// A document as the post office serves it: a JWS compact serialisation (RP-5 §1).
    public func fetchSigned(_ path: String) async throws -> String {
        let response = try await send("GET", path, accept: Self.joseType)
        guard let text = String(data: response.body, encoding: .utf8) else {
            throw OfficeError.malformedResponse("\(path): not text")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// RP-1 §7.2: the info document is signed by a key in DNS (`dnsKeys`, by key ID in hex); it
    /// adds keys that may sign the other documents, but cannot vouch for itself.
    public func info(dnsKeys: [String: Data]) async throws -> (document: InfoDocument, jws: String) {
        let jws = try await fetchSigned(Self.infoPath)
        return (try InfoDocument(SignedDocument.payload(of: jws, keys: dnsKeys)), jws)
    }

    public func revocations(acceptedKeys: [String: Data]) async throws -> RevocationList {
        try RevocationList(SignedDocument.payload(of: try await fetchSigned(Self.revocationsPath), keys: acceptedKeys))
    }

    public func postOffices(acceptedKeys: [String: Data]) async throws -> PostOfficeList {
        try PostOfficeList(SignedDocument.payload(of: try await fetchSigned(Self.postOfficesPath), keys: acceptedKeys))
    }

    public func gateways(acceptedKeys: [String: Data]) async throws -> GatewayList {
        try GatewayList(SignedDocument.payload(of: try await fetchSigned(Self.gatewaysPath), keys: acceptedKeys))
    }

    /// All four documents, each verified as RP-1 §7.2 says. `dnsKeys` are the keys in DNS (RP-1 §7.1).
    public func documents(dnsKeys: [String: Data]) async throws -> PostOfficeDocuments {
        let (info, infoJWS) = try await info(dnsKeys: dnsKeys)
        let accepted = JWS.acceptedKeys(dns: dnsKeys, infoJWS: infoJWS)
        return PostOfficeDocuments(
            info: info,
            revocations: try await revocations(acceptedKeys: accepted),
            postOffices: try await postOffices(acceptedKeys: accepted),
            gateways: try await gateways(acceptedKeys: accepted),
            infoJWS: infoJWS,
            acceptedKeys: accepted
        )
    }
}
