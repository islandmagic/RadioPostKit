// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §4 public documents (vectors/jws.json)")
struct DocumentTests {
    private struct Document {
        let name: String
        let path: String
        let payload: JSONValue
        let jws: String
    }

    private func documents() throws -> [Document] {
        let root = try VectorLoader.json(named: "jws") as! [String: Any]
        return try (root["documents"] as! [[String: Any]]).map {
            Document(
                name: $0["name"] as! String,
                path: $0["path"] as! String,
                payload: try JSONValue(vector: $0["payload"]!),
                jws: $0["jws"] as! String
            )
        }
    }

    @Test("verification: by the key in DNS, by a key only the info document lists, and the refusals")
    func verification() throws {
        let root = try VectorLoader.json(named: "jws") as! [String: Any]
        let world = try OfficeWorld()
        for entry in root["verification"] as! [[String: Any]] {
            let what = entry["what"] as! String
            let keys = try world.dnsKeys(kids: entry["dns_kids"] as! [String])
            let expected = entry["expect"] as! String
            do {
                _ = try SignedDocument.verify(entry["jws"] as! String, dnsKeys: keys, infoJWS: entry["info_jws"] as? String)
                #expect(expected == "ok", Comment(rawValue: what))
            } catch OfficeError.document(let code) {
                #expect(code.name == expected, Comment(rawValue: what))
            }
        }
    }

    @Test("the four documents verify and carry their payloads")
    func payloads() throws {
        let world = try OfficeWorld()
        let dns = try world.dnsKeys(kids: ["fbbd5f5c"])
        let all = try documents()
        let info = try #require(all.first { $0.name == "info" })
        for document in all {
            let payload = try SignedDocument.verify(document.jws, dnsKeys: dns, infoJWS: info.jws)
            #expect(payload == document.payload, Comment(rawValue: document.name))
        }
    }

    @Test("fetched from a post office: verified and read")
    func fetched() async throws {
        let world = try OfficeWorld()
        let dns = try world.dnsKeys(kids: ["fbbd5f5c"])
        let served = Dictionary(uniqueKeysWithValues: try documents().map { ($0.path, $0.jws) })
        let client = OfficeClient(baseURL: radiopostAPI, transport: ServedTransport(served: served))

        let all = try await client.documents(dnsKeys: dns)
        #expect(all.info.domains == ["radiopost.org"])
        #expect(all.info.operatorCallsign == "KK4ODA")
        #expect(all.info.gateways == .any)
        #expect(all.info.takesApplications == false)
        #expect(all.info.maxAirBytes == 65536)
        #expect(all.info.keys.count == 2)
        #expect(all.info.keys.allSatisfy { $0.postOfficeKey != nil })
        // The new key is in the info document only; it signs the revocation list.
        #expect(all.acceptedKeys.count == 2)
        #expect(all.revocations.serials == [1090])
        #expect(all.revocations.next == 1794170400)
        #expect(all.revocations.revocations.serials == [1090])
        #expect(all.postOffices.entries.map(\.domain) == ["hampost.org"])
        #expect(all.postOffices.entries.first?.api == hampostAPI)
        #expect(all.gateways.gateways.map(\.callsign) == ["KK4ODA-1", "N2CALL-5"])
        #expect(all.gateways.gateways.first?.operatorCallsign == "KK4ODA")
    }

    @Test("a document signed by a key neither in DNS nor in the info document is refused")
    func refusedWhenFetched() async throws {
        let world = try OfficeWorld()
        let served = Dictionary(uniqueKeysWithValues: try documents().map { ($0.path, $0.jws) })
        let client = OfficeClient(baseURL: radiopostAPI, transport: ServedTransport(served: served))
        // Another post office's key in DNS.
        let wrong = try world.dnsKeys(kids: ["84219d00"])
        await #expect(throws: OfficeError.document(.signatureInvalid)) {
            _ = try await client.info(dnsKeys: wrong)
        }
    }

    @Test("a gateway record keeps what it holds, and ignores a channel whose modem it does not know (RP-5 §4.4)")
    func gatewayRecord() throws {
        let record = try #require(GatewayRecord(try JSONValue(vector: [
            "callsign": "KK4ODA-1", "operator": "KK4ODA", "future": ["x": 1],
            "channels": [
                ["dial_hz": 3590000, "mode": "USB", "modem": "aether"],
                ["dial_hz": 7101000, "mode": "USB", "modem": "modem-from-the-future"],
            ],
        ])))
        #expect(record.members["future"] == ["x": 1])
        let channels = record.channels(knownModems: ["aether", "ardop"])
        #expect(channels.count == 1)
        #expect(channels.first?["dial_hz"]?.uint == 3590000)
    }

    @Test("what the info document says of approval and device grants (RP-5 §4.1); absent, neither")
    func infoOptions() throws {
        var members: [String: JSONValue] = ["version": 1, "domains": ["a.example"], "operator": "KK4ODA", "keys": []]
        let plain = try InfoDocument(.object(members))
        #expect(!plain.approvesAutomatically)
        #expect(!plain.takesDeviceGrants)
        members["approval"] = "automatic"
        members["device_grants"] = true
        let open = try InfoDocument(.object(members))
        #expect(open.approvesAutomatically)
        #expect(open.takesDeviceGrants)
    }

    @Test("a payload that is not the document is malformed")
    func wrongShape() {
        #expect(throws: OfficeError.document(.malformed)) { _ = try GatewayList(["issued": 1]) }
        #expect(throws: OfficeError.document(.malformed)) { _ = try RevocationList(["issued": 1, "serials": ["x"], "kids": []]) }
        #expect(throws: OfficeError.document(.malformed)) { _ = try InfoDocument(["version": 1]) }
    }
}
