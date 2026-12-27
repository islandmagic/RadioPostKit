// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §4.4 gateway lists (vectors/gateway-lists.json)")
struct GatewayListTests {
    private struct Served: Sendable {
        let info: String
        let gateways: String
    }

    private func loadRoot() throws -> [String: Any] {
        try VectorLoader.json(named: "gateway-lists") as! [String: Any]
    }

    private func records(_ values: Any) throws -> [GatewayRecord] {
        try (values as! [Any]).map { try #require(GatewayRecord(try JSONValue(vector: $0))) }
    }

    /// The order of records is not significant (the vector's rule).
    private func sorted(_ values: [JSONValue]) -> [String] {
        values.map { String(decoding: $0.serialized(), as: UTF8.self) }.sorted()
    }

    @Test("a client's list from its home's and every post office the home names", arguments: 0..<7)
    func cases(index: Int) async throws {
        let root = try loadRoot()
        let cases = root["cases"] as! [[String: Any]]
        let entry = cases[index]
        let what = entry["what"] as! String
        let expect = entry["expect"] as! [String: Any]

        let homeGateways = try records(root["home_gateways"]!)
        let all = try PostOfficeList(try JSONValue(vector: root["post_offices"]!))
        let byDomain = Dictionary(uniqueKeysWithValues: all.entries.map { ($0.domain, $0) })
        let taken = (entry["entries"] as! [String]).compactMap { byDomain[$0] }
        let list = PostOfficeList(issued: all.issued, entries: taken)

        var served: [String: Served] = [:]
        for (api, documents) in root["served"] as! [String: [String: String]] {
            served[api] = Served(info: documents["info"]!, gateways: documents["gateways"]!)
        }
        let reader = GatewayListReader { [served] api in
            let documents = served[api].map { ["/info": $0.info, "/gateways": $0.gateways] } ?? [:]
            return OfficeClient(baseURL: api, transport: ServedTransport(served: documents))
        }
        let result = try await reader.read(
            homeDomain: root["home"] as! String,
            homeGateways: homeGateways,
            policy: (entry["home_listed"] as! Bool) ? .listed : .any,
            postOffices: list
        )

        let expected = try (expect["gateways"] as! [Any]).map { try JSONValue(vector: $0) }
        #expect(sorted(result.gateways.map(\.json)) == sorted(expected), Comment(rawValue: what))
        // The home's own come first.
        #expect(result.gateways.prefix(homeGateways.count).map(\.postOffice) == homeGateways.map { _ in "radiopost.org" })
        #expect(result.fetched == expect["fetched"] as! [String], Comment(rawValue: what))
        #expect(result.ambiguous == Set(expect["ambiguous"] as! [String]), Comment(rawValue: what))
        #expect(
            result.leftOut.mapValues(\.name) == expect["left_out"] as! [String: String],
            Comment(rawValue: what)
        )
        #expect(
            Set(result.gateways.filter(\.isAmbiguous).map(\.record.callsign)) == result.ambiguous,
            Comment(rawValue: what)
        )
    }

    @Test("when a gateway listens (listens_cases)")
    func listens() throws {
        for entry in try loadRoot()["listens_cases"] as! [[String: Any]] {
            let what = Comment(rawValue: entry["what"] as! String)
            let record = try #require(GatewayRecord(try JSONValue(vector: entry["record"]!)))
            let kept = try (entry["kept"] as? [Any]).map {
                try $0.map { try #require(ListeningWindow(try JSONValue(vector: $0))) }
            }
            #expect(record.listens == kept, what)
            let expect = entry["expect"] as! [String: Any]
            let state = record.listening(at: UInt64(entry["now"] as! Int))
            #expect(state.isOpen == expect["open"] as! Bool, what)
            #expect(state.changes == (expect["changes"] as? Int).map(UInt64.init), what)
        }
    }

    @Test("windows of any size neither trap nor search for ever")
    func hostileWindows() throws {
        let most = JSONValue.int(.max)
        let record = try #require(GatewayRecord(["callsign": "A-1", "listens": [
            ["every_s": most, "at_s": .int(.max - 1), "length_s": most],
            ["every_s": 2, "at_s": 0, "length_s": 1],
            ["every_s": 2, "at_s": 1, "length_s": 1],
        ]]))
        #expect(record.listening(at: 0).isOpen)
        #expect(record.listening(at: .max).isOpen)
    }

    @Test("where a gateway is and how it transmits (site_cases)")
    func site() throws {
        for entry in try loadRoot()["site_cases"] as! [[String: Any]] {
            let what = Comment(rawValue: entry["what"] as! String)
            let record = try #require(GatewayRecord(try JSONValue(vector: entry["record"]!)))
            let site = entry["site"] as? [String: Any]
            #expect(record.site?.latitude == (site?["lat"] as? NSNumber)?.doubleValue, what)
            #expect(record.site?.longitude == (site?["lon"] as? NSNumber)?.doubleValue, what)
            #expect(record.site?.heightAboveGround == (site?["agl_m"] as? NSNumber)?.doubleValue, what)

            let channel = try #require(record.channels(knownModems: ["ax25"]).first)
            let read = GatewayStation(ofChannel: channel)
            let station = entry["station"] as! [String: Any]
            #expect(read.powerWatts == (station["power_w"] as? NSNumber)?.doubleValue, what)
            #expect(read.antenna?.rawValue == station["antenna"] as? String, what)
            #expect(read.heightAboveGround == (station["agl_m"] as? NSNumber)?.doubleValue, what)
            #expect(read.gainDBi == (station["gain_dbi"] as? NSNumber)?.doubleValue, what)
            #expect(read.azimuthDegrees == (station["azimuth_deg"] as? NSNumber)?.doubleValue, what)
        }
    }

    @Test("the home's record wins; a callsign in two other lists is ambiguous; one list twice is not")
    func merge() throws {
        func record(_ callsign: String, place: String) throws -> GatewayRecord {
            try #require(GatewayRecord(["callsign": .string(callsign), "place": .string(place)]))
        }
        let merged = GatewayListMerge.merge(
            homeDomain: "home.example",
            homeGateways: [try record("A-1", place: "home")],
            others: [
                ("one.example", [try record("A-1", place: "one"), try record("B-1", place: "one"), try record("C-1", place: "one"), try record("C-1", place: "one again")]),
                ("two.example", [try record("B-1", place: "two")]),
            ]
        )
        #expect(merged.ambiguous == ["B-1"])
        #expect(merged.gateways.map(\.postOffice) == ["home.example", "one.example", "one.example", "two.example"])
        #expect(merged.gateways.filter { $0.record.callsign == "A-1" }.map(\.record.place) == ["home"])
        #expect(merged.gateways.filter(\.isAmbiguous).map(\.postOffice) == ["one.example", "two.example"])
    }

    @Test("a cancelled read stops")
    func cancelled() async throws {
        let root = try loadRoot()
        let list = try PostOfficeList(try JSONValue(vector: root["post_offices"]!))
        let reader = GatewayListReader { api in
            OfficeClient(baseURL: api, transport: ServedTransport(served: [:]))
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader.read(homeDomain: "radiopost.org", homeGateways: [], policy: .any, postOffices: list)
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}
