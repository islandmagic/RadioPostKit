// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation

/// A new application for an account, made over the air (RP-3 §5.11, RP-5 §6.11).
public struct RadioApplication: Sendable {
    /// What shows the post office who applies.
    public enum Applicant: Sendable, Hashable {
        /// The applicant's name, for the operators to decide on.
        case named(String)
        /// An enrollment code the post office's operator gave. Only a tag made with it is sent, but
        /// anyone who hears the tag can work the code out in time: the post office takes a code as
        /// used at the first sight of its tag.
        case code(String)
    }

    /// The account asked for.
    public var address: String
    /// The applicant's base callsign (RP-0 §6.1).
    public var operatorCallsign: String
    public var applicant: Applicant
    /// Signs with the new device's key, which the credential will be issued for.
    public var signer: any Signer

    public init(address: String, operatorCallsign: String, applicant: Applicant, signer: any Signer) {
        self.address = Address.lowercased(address)
        self.operatorCallsign = operatorCallsign
        self.applicant = applicant
        self.signer = signer
    }

    static let tagByteCount = 16
    private static let tagContext = Data("RadioPost-apply-code-v1".utf8)
    private static let lineFeed = Data([0x0A])

    /// RP-3 §5.11: `address`, a line feed, `operator`, a line feed, then the gateway called.
    static func signedData(address: String, operatorCallsign: String, gateway: String) -> Data {
        Data(address.utf8) + lineFeed + Data(operatorCallsign.utf8) + lineFeed + Data(gateway.utf8)
    }

    /// RP-5 §6.11: the proof of a code. The code keys it in capitals, its hyphen kept.
    static func tag(code: String, device: Data, address: String, operatorCallsign: String) -> Data {
        var message = tagContext
        message.append(0x00)
        message += device + Data(address.utf8) + lineFeed + Data(operatorCallsign.utf8)
        let key = SymmetricKey(data: Data(code.uppercased().utf8))
        return Data(Data(HMAC<SHA256>.authenticationCode(for: message, using: key)).prefix(tagByteCount))
    }
}

/// An application's ID: 16 bytes on the air, `ap_` and their base64url over the Internet
/// (RP-3 §5.11, RP-5 §6.7).
public struct ApplicationID: Sendable, Hashable {
    public static let byteCount = 16
    static let prefix = "ap_"

    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    public init?(text: String) {
        guard text.hasPrefix(Self.prefix),
              let bytes = JWS.base64URLDecode(String(text.dropFirst(Self.prefix.count)))
        else {
            return nil
        }
        self.init(bytes: bytes)
    }

    /// As `OfficeClient.applicationStatus(id:device:)` takes it, for when there is Internet again.
    public var text: String { Self.prefix + JWS.base64URLEncode(bytes) }
}

/// A gateway's answer to an application (RP-3 §5.12), as it came. Nothing in it is proven: any
/// station can answer as a gateway. `unconfirmed(device:address:operatorCallsign:at:)` checks the
/// credential, and the user the key.
public struct RadioApplicationAnswer: Sendable, Hashable {
    /// RP-3 §5.12 key 1, as RP-5 §6.7's.
    public enum Status: Sendable, Hashable {
        /// The operators have still to decide; the post office forgets it at `expires`.
        case pending(expires: UInt64)
        case approved(Credential)
        case declined
        /// An enrollment code comes by post.
        case postcard
    }

    private enum StatusNumber {
        static let pending: UInt64 = 0
        static let approved: UInt64 = 1
        static let declined: UInt64 = 2
        static let postcard: UInt64 = 3
    }

    public var status: Status
    /// To ask after it, in a later call or over the Internet.
    public var application: ApplicationID
    /// For the applicant: why it was declined.
    public var text: String?
    /// The post office's public keys, as the gateway holds them.
    public var keys: [Data]
    /// The post office's base URL.
    public var api: String?
    /// The gateway's clock.
    public var time: UInt64

    /// `nil` when `APPLIED` is not as RP-3 §5.12 says.
    init?(_ pdu: PDU) {
        guard pdu.type == .applied,
              let number = pdu.uint(AppliedKey.status),
              let application = pdu.data(AppliedKey.application).flatMap({ ApplicationID(bytes: $0) }),
              let listed = pdu[AppliedKey.keys]?.arrayValue,
              let time = pdu.uint(AppliedKey.time)
        else {
            return nil
        }
        let keys = listed.compactMap(\.dataValue).filter { $0.count == Ed25519.publicKeyCount }
        guard keys.count == listed.count else { return nil }
        for key in [AppliedKey.text, AppliedKey.api] where pdu[key] != nil && pdu.text(key) == nil { return nil }
        switch number {
        case StatusNumber.pending:
            guard let expires = pdu.uint(AppliedKey.expires) else { return nil }
            status = .pending(expires: expires)
        case StatusNumber.approved:
            guard let credential = pdu.data(AppliedKey.credential).flatMap({ Credential(bytes: $0) }) else {
                return nil
            }
            status = .approved(credential)
        case StatusNumber.declined: status = .declined
        case StatusNumber.postcard: status = .postcard
        default: return nil
        }
        self.application = application
        self.text = pdu.text(AppliedKey.text)
        self.keys = keys
        self.api = pdu.text(AppliedKey.api)
        self.time = time
    }

    /// The credential of an approved application, checked against what was asked and the keys that
    /// came with it (RP-1 §5), for the user to confirm. `nil` when the answer carries none.
    ///
    /// - Parameter now: This station's clock, in Unix seconds.
    /// - Throws: `not-authorized` for a credential for another device, account or callsign;
    ///   otherwise RP-1 §5's error.
    public func unconfirmed(
        device: Data,
        address: String,
        operatorCallsign: String,
        at now: UInt64
    ) throws(ErrorCode) -> UnconfirmedCredential? {
        guard case .approved(let credential) = status else { return nil }
        let body = credential.body
        guard body.devicePublicKey == device, Address.same(body.address, address),
              body.operatorCallsign == operatorCallsign.uppercased()
        else {
            throw .notAuthorized
        }
        for key in keys.map(PostOfficeKey.knownOnlyFromDNS(publicKey:)) where key.keyID == credential.opened.keyID {
            let store = PostOfficeKeyStore(keysByDomain: [body.domain: [key]])
            switch credential.verify(postOffices: store, now: now) {
            case nil: return UnconfirmedCredential(credential: credential, key: key)
            case .credentialInvalid?: continue
            case let code?: throw code
            }
        }
        throw .credentialInvalid
    }
}

/// A credential that came by radio, and the key that signed it. The gateway gave both, so they prove
/// nothing yet: show `fingerprint` and keep neither until the user says it matches a copy that came
/// another way, a printed card or the operator's voice (RP-1 §7.6, RP-3 §5.12).
public struct UnconfirmedCredential: Sendable, Hashable {
    public let credential: Credential
    public let key: PostOfficeKey

    /// What the user compares, as `fbbd 5f5c 4b59 770c`.
    public var fingerprint: String { key.fingerprint }
}
