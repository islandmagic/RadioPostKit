// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// `POST /auth/challenge`'s answer (RP-5 §3.1): good for one login, until `expires`.
public struct LoginChallenge: Sendable, Hashable {
    /// As written in the answer, which the login sends back unchanged.
    public var nonceText: String
    /// The 32 random bytes.
    public var nonce: Data
    public var expires: UInt64

    public init(nonceText: String, nonce: Data, expires: UInt64) {
        self.nonceText = nonceText
        self.nonce = nonce
        self.expires = expires
    }
}

/// `POST /auth/token`'s answer (RP-5 §3.2).
public struct LoginToken: Sendable, Hashable {
    public var token: String
    public var expires: UInt64
    public var address: String
    public var operatorCallsign: String
    public var flags: CredentialFlags
    /// The token may use the operator endpoints (RP-5 §7.1).
    public var office: Bool
    /// The credential has expired, or the post office revoked the key that signed it. The token
    /// serves `renewCredential()` alone, and any other call is `credential-revoked`: renew at once
    /// and log in again with the new credential.
    public var renewOnly: Bool

    public init(
        token: String,
        expires: UInt64,
        address: String,
        operatorCallsign: String,
        flags: CredentialFlags,
        office: Bool = false,
        renewOnly: Bool = false
    ) {
        self.token = token
        self.expires = expires
        self.address = address
        self.operatorCallsign = operatorCallsign
        self.flags = flags
        self.office = office
        self.renewOnly = renewOnly
    }

    /// Whether the token has run out at `now`, in Unix seconds.
    public func isExpired(at now: UInt64) -> Bool {
        now >= expires
    }
}

extension OfficeClient {
    public static let nonceByteCount = 32

    /// RP-5 §3.1.
    public func challenge() async throws -> LoginChallenge {
        let path = "/auth/challenge"
        let answer = try await sendForObject("POST", path)
        let text = try Self.required("nonce", in: answer, as: path)
        guard let nonce = JWS.base64URLDecode(text), nonce.count == Self.nonceByteCount,
              let expires = answer["expires"]?.uint
        else {
            throw OfficeError.malformedResponse("\(path): nonce is not 32 bytes, or no expires")
        }
        return LoginChallenge(nonceText: text, nonce: nonce, expires: expires)
    }

    /// RP-5 §3.2: signs the challenge's nonce and this client's base URL with the credential's
    /// device key, under `RadioPost-api-login-v1`.
    public func token(
        credential: Credential,
        challenge: LoginChallenge,
        signer: Signer
    ) async throws -> OfficeSession {
        guard signer.publicKey == credential.body.devicePublicKey else {
            throw OfficeError.invalidArgument("the signer is not the credential's device key")
        }
        let signature = try APISignatures.login(nonce: challenge.nonce, baseURL: baseURL, signer: signer)
        let path = "/auth/token"
        let answer = try await sendForObject("POST", path, body: [
            "credential": .string(JWS.base64URLEncode(credential.bytes)),
            "nonce": .string(challenge.nonceText),
            "signature": .string(JWS.base64URLEncode(signature)),
        ])
        let login = LoginToken(
            token: try Self.required("token", in: answer, as: path),
            expires: try Self.number("expires", in: answer, as: path),
            address: try Self.required("address", in: answer, as: path),
            operatorCallsign: try Self.required("operator", in: answer, as: path),
            flags: CredentialFlags(rawValue: try Self.number("flags", in: answer, as: path)),
            office: answer["office"]?.bool ?? false,
            renewOnly: answer["renew_only"]?.bool ?? false
        )
        return OfficeSession(client: self, login: login)
    }

    /// RP-5 §3: a challenge, then the token for it.
    public func login(credential: Credential, signer: Signer) async throws -> OfficeSession {
        let challenge = try await challenge()
        return try await token(credential: credential, challenge: challenge, signer: signer)
    }

    /// A whole-number member of an answer that must be there.
    static func number(_ key: String, in value: JSONValue, as path: String) throws -> UInt64 {
        guard let number = value[key]?.uint else {
            throw OfficeError.malformedResponse("\(path): no \(key)")
        }
        return number
    }
}

/// A client logged in: its token is sent as `Authorization: Bearer` (RP-5 §3.2). A `401` means the
/// token ran out or ended with a revocation (`OfficeError.needsLogin`): log in again.
public struct OfficeSession: Sendable {
    public let client: OfficeClient
    public let login: LoginToken

    public init(client: OfficeClient, login: LoginToken) {
        self.client = client
        self.login = login
    }

    func send(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> HTTPResponse {
        try await client.send(method, path, token: login.token, body: body)
    }

    func sendForObject(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> JSONValue {
        try await client.sendForObject(method, path, token: login.token, body: body)
    }
}
