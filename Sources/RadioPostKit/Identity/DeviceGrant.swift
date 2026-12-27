// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Why a device grant was not made (RP-5 §6.10).
public enum DeviceGrantError: Error, Sendable, Hashable {
    /// The signer is not the credential's device key.
    case notTheDeviceKey
    /// A gateway's credential grants nothing.
    case gatewayCredential
    /// A grant lasts an hour at most, and more than nothing.
    case lifetime
}

/// A device grant (RP-5 §6.10): with it, a device that holds an account's credential lets one new
/// device enroll in the account, with no operator in the loop.
///
/// It is a bearer secret for as long as it lasts: whoever holds its text can add a device to the
/// account. Show it only when the user asks, never log it, and forget it once shown.
public struct DeviceGrant: Sendable, Hashable {
    public static let formatVersion: UInt64 = 1
    public static let idByteCount = 16
    /// The longest a grant may last, in seconds.
    public static let maxLifetime: UInt64 = 3600
    /// Ten minutes: enough to move it between two screens.
    public static let usualLifetime: UInt64 = 600

    private static let memberCount = 5

    /// The granting device's credential. The new one has its address, operator and flags.
    public let credential: Credential
    /// 16 random bytes, which tell this grant from any other.
    public let id: Data
    /// When it stops being good, in Unix seconds.
    public let expires: UInt64
    /// The base URL of the post office that issued the credential (RP-5 §1).
    public let baseURL: String
    public let signature: Data

    /// Makes a grant for one new device. `signer` is the credential's device key.
    public static func make(
        credential: Credential,
        baseURL: String,
        signer: Signer,
        now: UInt64,
        lifetime: UInt64 = usualLifetime
    ) throws -> DeviceGrant {
        let id = Data((0..<idByteCount).map { _ in UInt8.random(in: .min ... .max) })
        guard (1...maxLifetime).contains(lifetime) else { throw DeviceGrantError.lifetime }
        return try make(credential: credential, baseURL: baseURL, signer: signer, id: id, expires: now + lifetime)
    }

    /// As `make`, with the ID and expiry given, for the vectors.
    static func make(
        credential: Credential,
        baseURL: String,
        signer: Signer,
        id: Data,
        expires: UInt64
    ) throws -> DeviceGrant {
        guard signer.publicKey == credential.body.devicePublicKey else { throw DeviceGrantError.notTheDeviceKey }
        guard !credential.body.flags.contains(.gateway) else { throw DeviceGrantError.gatewayCredential }
        let body = CBOR.encode(body(credential: credential, id: id, expires: expires, baseURL: baseURL))
        return DeviceGrant(
            credential: credential,
            id: id,
            expires: expires,
            baseURL: baseURL,
            signature: try Ed25519.sign(context: .deviceGrant, data: body, signer: signer)
        )
    }

    private init(credential: Credential, id: Data, expires: UInt64, baseURL: String, signature: Data) {
        self.credential = credential
        self.id = id
        self.expires = expires
        self.baseURL = baseURL
        self.signature = signature
    }

    /// Reads a grant; `nil` when it has another member, a type that is not §6.10's, or an encoding
    /// that is not deterministic.
    public init?(bytes: Data) {
        guard let value = try? CBOR.decode(bytes),
              let items = value.arrayValue, items.count == 2,
              let members = items[0].mapValue, members.count == Self.memberCount,
              members[1]?.uint == Self.formatVersion,
              let credential = members[2]?.dataValue.flatMap({ Credential(bytes: $0) }),
              let id = members[3]?.dataValue, id.count == Self.idByteCount,
              let expires = members[4]?.uint,
              let baseURL = members[5]?.stringValue,
              let signature = items[1].dataValue, signature.count == Ed25519.signatureCount
        else {
            return nil
        }
        self.init(credential: credential, id: id, expires: expires, baseURL: baseURL, signature: signature)
    }

    /// Reads a grant from its text, as the user pasted or scanned it.
    public init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bytes = JWS.base64URLDecode(trimmed) else { return nil }
        self.init(bytes: bytes)
    }

    /// The deterministic CBOR of the body, which the signature covers.
    public var body: Data {
        CBOR.encode(Self.body(credential: credential, id: id, expires: expires, baseURL: baseURL))
    }

    public var bytes: Data {
        CBOR.encode([
            Self.body(credential: credential, id: id, expires: expires, baseURL: baseURL),
            .bytes(signature),
        ])
    }

    /// The grant as the user carries it to the new device, copied, pasted or as a QR code.
    public var text: String { JWS.base64URLEncode(bytes) }

    /// Whether the credential's device key signed it.
    public var isSignedByItsDevice: Bool {
        Ed25519.verify(
            context: .deviceGrant,
            data: body,
            signature: signature,
            publicKey: credential.body.devicePublicKey
        )
    }

    private static func body(credential: Credential, id: Data, expires: UInt64, baseURL: String) -> CBORValue {
        [
            1: .unsigned(formatVersion),
            2: .bytes(credential.bytes),
            3: .bytes(id),
            4: .unsigned(expires),
            5: .text(baseURL),
        ]
    }
}

extension DeviceGrant: CustomStringConvertible, CustomDebugStringConvertible {
    /// Without the grant itself, which is a secret.
    public var description: String { "DeviceGrant(expires: \(expires))" }
    public var debugDescription: String { description }
}
