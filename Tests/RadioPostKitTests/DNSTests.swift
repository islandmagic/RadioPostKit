// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-1 §7 DNS and trust")
struct DNSTests {
    @Test("TXT records match dns.json")
    func records() throws {
        let root = try VectorLoader.json(named: "dns") as! [String: Any]
        for entry in root["records"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let txt = entry["txt"] as! String
            let parsed = RadiopostTXTRecord.parse(txt)
            if entry["result"] is NSNull || entry["result"] == nil {
                #expect(parsed == nil, Comment(rawValue: what))
                continue
            }
            let result = entry["result"] as! [String: Any]
            switch result["t"] as! String {
            case "api":
                guard case .api(let url) = parsed else {
                    Issue.record("expected api for \(what)")
                    continue
                }
                #expect(url == result["url"] as! String, Comment(rawValue: what))
            case "key":
                guard case .key(let kid, _) = parsed else {
                    Issue.record("expected key for \(what)")
                    continue
                }
                #expect(kid.hex == result["kid"] as! String, Comment(rawValue: what))
            default:
                Issue.record("unknown t in \(what)")
            }
        }
    }

    @Test("API of a record set matches dns.json")
    func recordSets() throws {
        let root = try VectorLoader.json(named: "dns") as! [String: Any]
        for entry in root["record_sets"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let texts = entry["txts"] as! [String]
            let api = RadiopostTXTRecord.api(of: texts)
            if entry["api"] is NSNull || entry["api"] == nil {
                #expect(api == nil, Comment(rawValue: what))
            } else {
                let expected = entry["api"] as! String
                #expect(api == expected, Comment(rawValue: what))
            }
        }
    }

    @Test("gateway trust cases match dns.json")
    func trustCases() throws {
        let root = try VectorLoader.json(named: "dns") as! [String: Any]
        let foundRaw = root["found"] as! [String: String]
        var found: [String: PostOfficeDiscovery] = [:]
        for (domain, how) in foundRaw {
            if how == "dns" {
                found[domain] = .dns
            } else if how.hasPrefix("list:") {
                found[domain] = .list(from: String(how.dropFirst(5)))
            }
        }

        for entry in root["trust_cases"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let domain = entry["domain"] as! String
            let blocked = Set(entry["blocked"] as! [String])
            let only: Set<String>?
            if entry["only"] is NSNull || entry["only"] == nil {
                only = nil
            } else {
                only = Set(entry["only"] as! [String])
            }
            let expect = entry["expect"] as! Bool
            let result = GatewayTrust.trusts(
                domain: domain,
                found: found,
                blocked: blocked,
                only: only
            )
            #expect(result == expect, Comment(rawValue: what))
        }
    }

    @Test("office meeting cases match dns.json")
    func officeCases() throws {
        let root = try VectorLoader.json(named: "dns") as! [String: Any]
        let office = root["office"] as! [String: Any]
        let own = Set(office["own"] as! [String])
        let accepted = Set(office["accepted"] as! [String])
        let blocked = Set(office["blocked"] as! [String])
        let zone = office["zone"] as! [String: [String]]

        for entry in root["office_cases"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let domain = entry["domain"] as! String
            let expect = entry["expect"] as! String
            let records = zone[domain] ?? []
            let result = PostOfficeMeeting.classify(
                domain: domain,
                records: records,
                own: own,
                accepted: accepted,
                blocked: blocked
            )
            #expect(result.rawValue == expect, Comment(rawValue: what))
        }
    }
}
