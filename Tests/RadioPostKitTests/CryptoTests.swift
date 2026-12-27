// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-0 §5 cryptography")
struct CryptoTests {
    @Test("key IDs match keys.json")
    func keyIDs() throws {
        let root = try VectorLoader.json(named: "keys") as! [String: Any]
        let keys = root["keys"] as! [[String: Any]]
        for key in keys {
            let publicHex = key["public_hex"] as! String
            let kidHex = key["kid_hex"] as! String
            let publicKey = try #require(Data(hexString: publicHex))
            #expect(KeyID.of(publicKey: publicKey).hex == kidHex, Comment(rawValue: key["label"] as! String))
        }
    }

    @Test("CryptoKit verifies deterministic vector signatures")
    func verifyVectorSignatures() throws {
        let root = try VectorLoader.json(named: "statements") as! [String: Any]
        let statements = root["statements"] as! [[String: Any]]
        let keysRoot = try VectorLoader.json(named: "keys") as! [String: Any]
        let keys = Dictionary(
            uniqueKeysWithValues: (keysRoot["keys"] as! [[String: Any]]).map {
                ($0["label"] as! String, $0)
            }
        )

        // statements name a credential; look up device from credentials.json
        let credRoot = try VectorLoader.json(named: "credentials") as! [String: Any]
        let credentials = Dictionary(
            uniqueKeysWithValues: (credRoot["credentials"] as! [[String: Any]]).map {
                ($0["name"] as! String, $0)
            }
        )

        for statement in statements {
            let name = statement["name"] as! String
            let credentialName = statement["credential"] as! String
            let cred = try #require(credentials[credentialName])
            let deviceLabel = cred["device"] as! String
            let device = try #require(keys[deviceLabel])
            let publicKey = try #require(Data(hexString: device["public_hex"] as! String))
            let statementBytes = try #require(Data(hexString: statement["statement_hex"] as! String))
            let signature = try #require(Data(hexString: statement["signature_hex"] as! String))
            let signedInput = try #require(Data(hexString: statement["signed_input_hex"] as! String))

            #expect(
                SignatureContext.session.signedInput(over: statementBytes) == signedInput,
                Comment(rawValue: "signed input \(name)")
            )
            #expect(
                Ed25519.verify(
                    context: .session,
                    data: statementBytes,
                    signature: signature,
                    publicKey: publicKey
                ),
                Comment(rawValue: "verify \(name)")
            )
        }
    }

    @Test("CryptoKit signing verifies; may not match vector hex")
    func cryptoKitSigningBehaviour() throws {
        let keysRoot = try VectorLoader.json(named: "keys") as! [String: Any]
        let key = try #require(
            (keysRoot["keys"] as! [[String: Any]]).first { $0["label"] as! String == "device:facundo" }
        )
        let seed = try #require(Data(hexString: key["seed_hex"] as! String))
        let publicKey = try #require(Data(hexString: key["public_hex"] as! String))
        let signer = try Ed25519.PrivateKeySigner(seed: seed)
        #expect(signer.publicKey == publicKey)

        let message = Data("hello RadioPost".utf8)
        let signature = try signer.sign(message)
        #expect(Ed25519.Verifier().verify(signature: signature, over: message, publicKey: publicKey))

        // Document whether CryptoKit matches a second signature (deterministic vs hedged).
        let signature2 = try signer.sign(message)
        if signature != signature2 {
            // Hedged: vector replays must inject signatures. See docs/SPEC_NOTES.md.
            #expect(Ed25519.Verifier().verify(signature: signature2, over: message, publicKey: publicKey))
        }
    }

    @Test("JWS verification matches jws.json")
    func jwsVerification() throws {
        let root = try VectorLoader.json(named: "jws") as! [String: Any]
        let keysRoot = try VectorLoader.json(named: "keys") as! [String: Any]
        let allKeys = Dictionary(
            uniqueKeysWithValues: (keysRoot["keys"] as! [[String: Any]]).map {
                ($0["kid_hex"] as! String, Data(hexString: $0["public_hex"] as! String)!)
            }
        )

        let cases = root["verification"] as! [[String: Any]]
        for entry in cases {
            let what = entry["what"] as! String
            let jws = entry["jws"] as! String
            let expect = entry["expect"] as! String
            let dnsKids = entry["dns_kids"] as! [String]
            var keys: [String: Data] = [:]
            for kid in dnsKids {
                keys[kid] = allKeys[kid]
            }
            if let info = entry["info_jws"] as? String, !info.isEmpty {
                keys = JWS.acceptedKeys(dns: keys, infoJWS: info)
            }
            let verdict = JWS.verify(jws, keys: keys)
            switch expect {
            case "ok":
                guard case .ok = verdict else {
                    Issue.record("expected ok for \(what), got \(verdict)")
                    continue
                }
            case "malformed":
                #expect(verdict == .malformed, Comment(rawValue: what))
            case "signature-invalid":
                #expect(verdict == .signatureInvalid, Comment(rawValue: what))
            default:
                Issue.record("unknown expect \(expect)")
            }
        }
    }
}
