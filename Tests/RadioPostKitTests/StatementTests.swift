// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-1 §6 statements")
struct StatementTests {
    @Test("statement encodings match statements.json")
    func encodings() throws {
        let root = try VectorLoader.json(named: "statements") as! [String: Any]
        for entry in root["statements"] as! [[String: Any]] {
            let name = entry["name"] as! String
            let bytes = try #require(Data(hexString: entry["statement_hex"] as! String))
            let statement = try SessionStatement.decode(bytes)
            #expect(statement.encoded.lowercaseHex == bytes.lowercaseHex, Comment(rawValue: name))
            let signedInput = try #require(Data(hexString: entry["signed_input_hex"] as! String))
            #expect(
                SignatureContext.session.signedInput(over: bytes) == signedInput,
                Comment(rawValue: name)
            )
        }
    }

    @Test("statement verification matches statements.json")
    func verification() throws {
        let root = try VectorLoader.json(named: "statements") as! [String: Any]
        let credRoot = try VectorLoader.json(named: "credentials") as! [String: Any]
        let credentials = Dictionary(
            uniqueKeysWithValues: (credRoot["credentials"] as! [[String: Any]]).map {
                ($0["name"] as! String, $0)
            }
        )

        for entry in root["verification"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let expect = entry["expect"] as! String
            let statement = try SessionStatement.decode(
                Data(hexString: entry["statement_hex"] as! String)!
            )
            let signature = Data(hexString: entry["signature_hex"] as! String)!
            let credName = entry["credential"] as! String
            let credBytes = Data(hexString: credentials[credName]!["credential_hex"] as! String)!
            let credential = try #require(Credential(bytes: credBytes))

            let role = SessionStatement.VerifierRole(
                rawValue: entry["verifier_role"] as! String
            )!
            let now = UInt64(entry["now"] as! Int)
            let challenge: Data? = (entry["challenge_hex"] as? String).flatMap(Data.init(hexString:))
            let sentNonce: Data? = (entry["sent_nonce_hex"] as? String).flatMap(Data.init(hexString:))

            var seen: [(address: String, nonce: Data)] = []
            if let seenList = entry["seen"] as? [[Any]] {
                for item in seenList {
                    let address = item[0] as! String
                    let nonceHex = item[1] as! String
                    seen.append((address, Data(hexString: nonceHex)!))
                }
            }

            let result = statement.verify(
                signature: signature,
                credentialBody: credential.body,
                me: entry["verifier"] as! String,
                now: now,
                challenge: challenge,
                seen: seen,
                sentNonce: sentNonce,
                verifierRole: role
            )
            if expect == "ok" {
                #expect(result == nil, Comment(rawValue: what))
            } else {
                #expect(
                    result?.name == expect,
                    Comment(rawValue: "\(what): got \(String(describing: result?.name))")
                )
            }
        }
    }
}
