// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-1 §4–§5 credentials")
struct CredentialTests {
    @Test("credential encodings and hashes match credentials.json")
    func encodings() throws {
        let root = try VectorLoader.json(named: "credentials") as! [String: Any]
        for entry in root["credentials"] as! [[String: Any]] {
            let name = entry["name"] as! String
            let bytes = try #require(Data(hexString: entry["credential_hex"] as! String))
            let credential = try #require(Credential(bytes: bytes))
            #expect(credential.hash.lowercaseHex == entry["credential_hash_hex"] as! String, Comment(rawValue: name))
            #expect(credential.opened.keyID.hex == entry["kid_hex"] as! String, Comment(rawValue: name))
            let body = entry["body"] as! [String: Any]
            #expect(credential.body.address == body["address"] as! String)
            #expect(credential.body.serial == UInt64(body["serial"] as! Int))
        }
    }

    @Test("credential verification matches credentials.json")
    func verification() throws {
        let root = try VectorLoader.json(named: "credentials") as! [String: Any]
        let keysRoot = try VectorLoader.json(named: "keys") as! [String: Any]
        let credentialsByName = Dictionary(
            uniqueKeysWithValues: (root["credentials"] as! [[String: Any]]).map {
                ($0["name"] as! String, $0["credential_hex"] as! String)
            }
        )

        for entry in root["verification"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let expect = entry["expect"] as! String
            let now = UInt64(entry["now"] as! Int)
            let need = CredentialFlags.named(entry["need"] as! [String])
            let domains = entry["known_post_offices"] as! [String]

            let hex: String
            if let name = entry["credential"] as? String {
                hex = credentialsByName[name]!
            } else {
                hex = entry["credential_hex"] as! String
            }
            let bytes = try #require(Data(hexString: hex))

            guard let credential = Credential(bytes: bytes) else {
                #expect(expect == "credential-invalid", Comment(rawValue: what))
                continue
            }

            let dnsOnlyKids = Set((entry["dns_only_kids"] as? [String]) ?? [])
            var store = PostOfficeKeyStore()
            for key in keysRoot["keys"] as! [[String: Any]] {
                let label = key["label"] as! String
                guard label.hasPrefix("po:") else { continue }
                let domain = label.split(separator: ":").dropFirst().first.map(String.init) ?? ""
                guard domains.contains(domain) else { continue }
                let publicKey = Data(hexString: key["public_hex"] as! String)!
                let kidHex = key["kid_hex"] as! String
                let officeKey: PostOfficeKey
                if dnsOnlyKids.contains(kidHex) {
                    officeKey = .knownOnlyFromDNS(publicKey: publicKey)
                } else {
                    officeKey = PostOfficeKey(
                        publicKey: publicKey,
                        notBefore: UInt64(key["not_before"] as! Int),
                        notAfter: UInt64(key["not_after"] as! Int)
                    )
                }
                store.add(domain: domain, key: officeKey)
            }

            var revStore = RevocationStore()
            for (domain, value) in entry["revoked"] as! [String: Any] {
                let dict = value as! [String: Any]
                var set = RevocationSet()
                if let serials = dict["serials"] as? [Int] {
                    set.serials = Set(serials.map(UInt64.init))
                }
                if let kids = dict["kids"] as? [String] {
                    set.keyIDs = Set(kids.compactMap(KeyID.init(hex:)))
                }
                revStore.byDomain[domain] = set
            }

            let result = credential.verify(
                postOffices: store,
                revocations: revStore,
                now: now,
                need: need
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
