// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §3 logging in")
struct LoginTests {
    /// Answers `POST /auth/challenge` with `nonce` and records the requests it gets.
    actor Recording: HTTPTransport {
        private(set) var requests: [(method: String, path: String, headers: [String: String])] = []
        let nonce: String

        init(nonce: String) {
            self.nonce = nonce
        }

        func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
            requests.append((method, path, headers))
            return HTTPResponse(status: 200, body: Data(#"{"nonce": "\#(nonce)", "expires": 1794326700}"#.utf8))
        }
    }

    @Test("a challenge whose nonce is not 32 bytes is refused")
    func shortNonce() async {
        let client = OfficeClient(baseURL: radiopostAPI, transport: Recording(nonce: "AAAA"))
        await #expect(throws: OfficeError.self) {
            _ = try await client.challenge()
        }
    }

    @Test("the challenge keeps the nonce's text and bytes")
    func challenge() async throws {
        let nonce = Data(repeating: 7, count: 32)
        let text = JWS.base64URLEncode(nonce)
        let transport = Recording(nonce: text)
        let challenge = try await OfficeClient(baseURL: radiopostAPI, transport: transport).challenge()
        #expect(challenge.nonceText == text)
        #expect(challenge.nonce == nonce)
        #expect(challenge.expires == 1794326700)
        let requests = await transport.requests
        #expect(requests.map(\.method) == ["POST"])
        #expect(requests.map(\.path) == ["/auth/challenge"])
    }

    @Test("a login for renewal alone says so (RP-5 §3.2)", arguments: [true, false])
    func renewOnly(said: Bool) async throws {
        let world = try OfficeWorld()
        let credentialBytes = try #require(Data(hexString: loginCredentialHex()))
        let credential = try #require(Credential(bytes: credentialBytes))
        let signer = try world.signer(forPublicKey: credential.body.devicePublicKey)
        let member = said ? #", "renew_only": true"# : ""
        let transport = Answering(body: """
        {"token": "tok_x", "expires": 1, "address": "a@b.example", "operator": "N0CALL", "flags": 3\(member)}
        """)
        let challenge = LoginChallenge(nonceText: "x", nonce: Data(repeating: 1, count: 32), expires: 1)
        let session = try await OfficeClient(baseURL: radiopostAPI, transport: transport)
            .token(credential: credential, challenge: challenge, signer: signer)
        #expect(session.login.renewOnly == said)
    }

    /// Answers every request with one body.
    private struct Answering: HTTPTransport {
        let body: String

        func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
            HTTPResponse(status: 200, body: Data(self.body.utf8))
        }
    }

    @Test("a signer that is not the credential's device key is refused before anything is signed")
    func wrongKey() async throws {
        let world = try OfficeWorld()
        let credentialBytes = try #require(Data(hexString: loginCredentialHex()))
        let credential = try #require(Credential(bytes: credentialBytes))
        let other = try world.signer(label: "device:facundo-tablet")
        let challenge = LoginChallenge(nonceText: "x", nonce: Data(repeating: 1, count: 32), expires: 1)
        let client = OfficeClient(baseURL: radiopostAPI, transport: Recording(nonce: ""))
        await #expect(throws: OfficeError.invalidArgument("the signer is not the credential's device key")) {
            _ = try await client.token(credential: credential, challenge: challenge, signer: other)
        }
    }

    private func loginCredentialHex() throws -> String {
        let root = try VectorLoader.json(named: "api") as! [String: Any]
        return (root["login"] as! [String: Any])["credential_hex"] as! String
    }
}
