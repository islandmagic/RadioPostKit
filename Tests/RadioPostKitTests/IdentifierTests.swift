// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-0 §6 identifiers")
struct IdentifierTests {
    private static let baseCallsignCases: [(callsign: String, base: String)] = {
        let root = try! VectorLoader.json(named: "statements") as! [String: Any]
        let rows = root["base_callsigns"] as! [[String: Any]]
        return rows.map { ($0["callsign"] as! String, $0["base"] as! String) }
    }()

    @Test("base callsigns match statements.json", arguments: baseCallsignCases)
    func baseCallsigns(callsign: String, base: String) {
        #expect(Callsign.base(of: callsign) == base)
    }

    @Test("sender text normalisation: CR LF then CR, then NFC (RP-0 §4.3, RP-2 §2)")
    func textNormalisation() {
        #expect(TextNormalisation.normalize("a\r\nb\rc") == "a\nb\nc")
        #expect(TextNormalisation.normalize("Cafe\u{0301}") == "Café")
    }

    @Test("content ID text round-trips and rejects invalid_ids")
    func contentIDText() throws {
        let root = try VectorLoader.json(named: "messages") as! [String: Any]
        let invalid = root["invalid_ids"] as! [[String: Any]]
        for entry in invalid {
            let text = entry["text"] as! String
            #expect(ContentID(text: text) == nil, Comment(rawValue: "should refuse \(text)"))
        }

        let messages = root["messages"] as! [[String: Any]]
        let first = messages[0]
        let hex = first["content_id_hex"] as! String
        let text = first["content_id_text"] as! String
        let id = try #require(ContentID(hex: hex))
        #expect(id.text == text)
        #expect(ContentID(text: text)?.bytes.lowercaseHex == hex)
    }

    @Test("error code names match RP-0 §9.3")
    func errorNames() {
        #expect(ErrorCode.malformed.name == "malformed")
        #expect(ErrorCode(name: "time-skew") == .timeSkew)
        #expect(ErrorCode(name: "already-have") == .alreadyHave)
        #expect(ErrorCode.allCases.count == 19)
    }

    @Test("a sender writes an address in lowercase, ASCII letters only (RP-0 §6.2)")
    func addressLowercased() {
        #expect(Address.lowercased("Ana.Lopez@HamPost.ORG") == "ana.lopez@hampost.org")
        #expect(Address.lowercased("JOSÉ@RadioPost.org") == "josÉ@radiopost.org")
    }

    @Test("two addresses are one when only ASCII letter case differs (RP-0 §6.2)")
    func addressEquality() {
        #expect(Address.same("ana@hampost.org", "Ana@HamPost.org"))
        #expect(!Address.same("ana@hampost.org", "ana@hampost.com"))
        // A letter outside ASCII is compared as it is.
        #expect(!Address.same("josé@radiopost.org", "JOSÉ@radiopost.org"))
        #expect(Address.among("ana@hampost.org", in: ["maria@example.com", "ANA@hampost.org"]))
        #expect(!Address.among("ana@hampost.org", in: []))
    }
}
