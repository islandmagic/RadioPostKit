// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-1 §7.3 a client follows its post office's keys")
struct KeyFollowingTests {
    private let old = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 1, count: 32))
    private let new = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 2, count: 32))
    private let other = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 3, count: 32))

    private func info(_ keys: [Ed25519.PrivateKeySigner], by signer: Ed25519.PrivateKeySigner) throws -> String {
        let listed = keys.map { key -> JSONValue in
            [
                "kid": .string(KeyID.of(publicKey: key.publicKey).hex),
                "public": .string(JWS.base64URLEncode(key.publicKey)),
                "not_before": 100, "not_after": 900,
            ]
        }
        return try JWS.sign(payload: JSONValue.object(["keys": .array(listed)]).serialized(), signer: signer)
    }

    private func dns(_ keys: Ed25519.PrivateKeySigner...) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: keys.map { (KeyID.of(publicKey: $0.publicKey).hex, $0.publicKey) })
    }

    private func held(_ key: Ed25519.PrivateKeySigner) -> PostOfficeKey {
        .knownOnlyFromDNS(publicKey: key.publicKey)
    }

    private func dated(_ key: Ed25519.PrivateKeySigner) -> PostOfficeKey {
        PostOfficeKey(publicKey: key.publicKey, notBefore: 100, notAfter: 900)
    }

    private func credential(by signer: Ed25519.PrivateKeySigner) throws -> Credential {
        try Credential.issue(
            body: Credential.Body(
                version: Credential.formatVersion, serial: 7, address: "wd5ema@radiopost.org",
                operatorCallsign: "WD5EMA", devicePublicKey: other.publicKey, issued: 200, expires: 800,
                flags: [.send, .receive]
            ),
            signer: signer
        )
    }

    @Test("DNS and the document it vouches for replace what was held, with the document's dates")
    func rotation() throws {
        let both = PostOfficeKey.followed(held: [held(old)], dns: dns(new, old), infoJWS: try info([new, old], by: new))
        #expect(both == [dated(new), dated(old)])
        // The old key revoked: in neither, so it goes.
        let after = PostOfficeKey.followed(held: both, dns: dns(new), infoJWS: try info([new], by: new))
        #expect(after == [dated(new)])
        // A key announced in the document before DNS has spread (RP-1 §7.2).
        let early = PostOfficeKey.followed(held: [held(old)], dns: dns(old), infoJWS: try info([old, new], by: old))
        #expect(early == [dated(old), dated(new)])
    }

    @Test("a document no key in DNS signed adds nothing")
    func forged() throws {
        let keys = PostOfficeKey.followed(held: [held(old)], dns: dns(old), infoJWS: try info([new], by: new))
        #expect(keys == [held(old)])
        #expect(PostOfficeKey.followed(held: [], dns: dns(old), infoJWS: nil) == [held(old)])
    }

    @Test("without DNS, only a document a held key signed changes anything")
    func withoutDNS() throws {
        let followed = PostOfficeKey.followed(held: [held(old)], dns: [:], infoJWS: try info([new, old], by: old))
        #expect(followed == [dated(new), dated(old)])
        #expect(PostOfficeKey.followed(held: [held(old)], dns: [:], infoJWS: try info([other], by: other)) == [held(old)])
        #expect(PostOfficeKey.followed(held: [held(old)], dns: [:], infoJWS: try info([], by: old)) == [held(old)])
        #expect(PostOfficeKey.followed(held: [held(old)], dns: [:], infoJWS: nil) == [held(old)])
    }

    @Test("or one signed by the key that signed the client's credential")
    func anchored() throws {
        let renewed = try credential(by: new)
        let followed = PostOfficeKey.followed(
            held: [held(old)], dns: [:], infoJWS: try info([new], by: new), credential: renewed
        )
        #expect(followed == [dated(new)])
        // It lists the credential's key, but another signed it.
        let byAnother = PostOfficeKey.followed(
            held: [held(old)], dns: [:], infoJWS: try info([new, other], by: other), credential: renewed
        )
        #expect(byAnother == [held(old)])
        // It does not list the credential's key.
        let without = PostOfficeKey.followed(
            held: [held(old)], dns: [:], infoJWS: try info([other], by: other), credential: renewed
        )
        #expect(without == [held(old)])
    }

    @Test("a key the user added by hand stays, as given")
    func pinned() throws {
        let byHand = held(other)
        let document = try info([new], by: new)
        #expect(PostOfficeKey.followed(held: [held(old)], pinned: [byHand], dns: dns(new), infoJWS: document) == [byHand, dated(new)])
        #expect(PostOfficeKey.followed(held: [], pinned: [held(new)], dns: dns(new), infoJWS: document) == [held(new)])
        #expect(PostOfficeKey.followed(held: [held(old)], pinned: [byHand], dns: [:], infoJWS: nil) == [byHand, held(old)])
    }

    @Test("a key's fingerprint, as people compare it (RP-1 §7.6, applications-radio.json)")
    func fingerprints() throws {
        let root = try VectorLoader.json(named: "applications-radio") as! [String: Any]
        let cases = root["fingerprints"] as! [[String: Any]]
        #expect(cases.count == 2)
        for entry in cases {
            let hex = try #require((entry["public_hex"] ?? entry["key_hex"]) as? String)
            let key = PostOfficeKey(publicKey: try #require(Data(hexString: hex)))
            #expect(key.fingerprint == entry["fingerprint"] as? String)
            #expect(key.fingerprint.replacingOccurrences(of: " ", with: "").hasPrefix(key.keyID.hex))
        }
    }
}
