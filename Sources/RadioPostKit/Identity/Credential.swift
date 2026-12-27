// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import CryptoKit

/// A RadioPost credential: untagged COSE_Sign1 (RP-1 §4).
public struct Credential: Sendable, Hashable {
    public static let formatVersion: UInt64 = 1
    public static let hashByteCount = 8
    public static let futureIssueSkew: UInt64 = 600

    public let bytes: Data
    public let body: Body
    public let opened: COSESign1.Opened

    public struct Body: Sendable, Hashable {
        public var version: UInt64
        public var serial: UInt64
        public var address: String
        public var operatorCallsign: String
        public var devicePublicKey: Data
        public var issued: UInt64
        public var expires: UInt64
        public var flags: CredentialFlags

        public var domain: String {
            if let at = address.lastIndex(of: "@") {
                return String(address[address.index(after: at)...]).lowercased()
            }
            return ""
        }
    }

    public var hash: Data {
        Data(SHA256.hash(data: bytes).prefix(Self.hashByteCount))
    }

    public init?(bytes: Data) {
        guard let opened = COSESign1.open(bytes) else { return nil }
        let payloadValue: CBORValue
        do {
            payloadValue = try CBOR.decode(opened.payload)
        } catch {
            return nil
        }
        guard let body = Self.parseBody(payloadValue) else { return nil }
        self.bytes = bytes
        self.opened = opened
        self.body = body
    }

    /// Issue a credential (for tests / tooling). RP-1 §4.1.
    public static func issue(body: Body, signer: Signer) throws -> Credential {
        let map: [CBORValue: CBORValue] = [
            1: .unsigned(body.version),
            2: .unsigned(body.serial),
            3: .text(body.address),
            4: .text(body.operatorCallsign),
            5: .bytes(body.devicePublicKey),
            6: .unsigned(body.issued),
            7: .unsigned(body.expires),
            9: .unsigned(body.flags.rawValue),
        ]
        let payload = CBOR.encode(.map(map))
        let (_, _, object) = try COSESign1.sign(context: .credential, payload: payload, signer: signer)
        return Credential(bytes: object)!
    }

    /// Verify per RP-1 §5, in order. Returns `nil` on success or an `ErrorCode`.
    public func verify(
        postOffices: PostOfficeKeyStore,
        revocations: RevocationStore = RevocationStore(),
        now: UInt64,
        need: CredentialFlags = [],
        verifier: SignatureVerifier = Ed25519.Verifier()
    ) -> ErrorCode? {
        // Step 1: decode / version — already done in init; missing body would have failed.
        guard body.version == Self.formatVersion else {
            return .credentialInvalid
        }

        // Step 2: known post office.
        let domain = body.domain
        let keys = postOffices.keys(for: domain)
        guard !keys.isEmpty else {
            return .unknownPostOffice
        }

        // Step 3: matching key in validity at issued, signature verifies.
        let matching = keys.filter {
            $0.keyID == opened.keyID && $0.isValid(atIssued: body.issued)
        }
        let signatureOK = matching.contains {
            COSESign1.verify(context: .credential, opened: opened, publicKey: $0.publicKey, verifier: verifier)
        }
        guard signatureOK else {
            return .credentialInvalid
        }

        // Step 4: clock before expires; issued not more than 600s in the future.
        if now >= body.expires {
            return .credentialExpired
        }
        if body.issued > now + Self.futureIssueSkew {
            return .credentialInvalid
        }

        // Step 5: revocation.
        let gone = revocations.set(for: domain)
        if gone.serials.contains(body.serial) || gone.keyIDs.contains(opened.keyID) {
            return .credentialRevoked
        }

        // Step 6: flags.
        if !need.isSubset(of: body.flags) {
            return .notAuthorized
        }

        return nil
    }

    private static func parseBody(_ value: CBORValue) -> Body? {
        guard case .map(let map) = value,
              let version = map[1]?.uint, version == formatVersion,
              let serial = map[2]?.uint,
              let address = map[3]?.stringValue,
              let op = map[4]?.stringValue,
              let device = map[5]?.dataValue, device.count == Ed25519.publicKeyCount,
              let issued = map[6]?.uint,
              let expires = map[7]?.uint,
              let flags = map[9]?.uint
        else {
            return nil
        }
        return Body(
            version: version,
            serial: serial,
            address: address,
            operatorCallsign: op,
            devicePublicKey: device,
            issued: issued,
            expires: expires,
            flags: CredentialFlags(rawValue: flags)
        )
    }
}
