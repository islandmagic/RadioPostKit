// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §4.6 gateway status (vectors/jws.json)")
struct GatewayStatusTests {
    /// The example list, fetched and verified, with the gateways the same post office lists.
    private func fetched() async throws -> GatewayStatusList {
        let root = try VectorLoader.json(named: "jws") as! [String: Any]
        let served = Dictionary(uniqueKeysWithValues: (root["documents"] as! [[String: Any]]).map {
            ($0["path"] as! String, $0["jws"] as! String)
        })
        let client = OfficeClient(baseURL: radiopostAPI, transport: ServedTransport(served: served))
        let documents = try await client.documents(dnsKeys: try OfficeWorld().dnsKeys(kids: ["fbbd5f5c"]))
        return try #require(try await client.gatewayStatus(
            acceptedKeys: documents.acceptedKeys, listed: documents.gateways.gateways
        ))
    }

    @Test("a current report says what the gateway does now; an old one does not")
    func example() async throws {
        let list = try await fetched()
        let on = try #require(list.statuses["KK4ODA-1"])
        let report = try #require(on.report(at: list.issued))
        #expect(report.state == .listening)
        #expect(!report.isPartlyWorking)
        #expect(report.isUp(dialHz: 3_590_000, modem: "aether") == true)
        #expect(report.isUp(dialHz: 3_590_000, modem: "ardop") == nil)
        #expect(report.carried == 1_794_135_600)

        let old = try #require(list.statuses["N2CALL-5"])
        #expect(old.report(at: list.issued) == nil)
        #expect(old.lastReport?.problems == ["modem-away"])
        #expect(old.lastReport?.isPartlyWorking == true)
        #expect(old.lastReport?.isUp(dialHz: 145_050_000, modem: "ax25") == false)
    }

    private func list(_ entries: [JSONValue], listed: [String] = ["A-1"]) throws -> GatewayStatusList {
        let records = try listed.map { try #require(GatewayRecord(["callsign": .string($0)])) }
        return try GatewayStatusList(["issued": 1000, "status": .array(entries)], listed: records)
    }

    private func entry(_ callsign: String = "A-1", state: String = "listening", problems: [JSONValue] = []) -> JSONValue {
        [
            "callsign": .string(callsign), "seen": 6000, "reported": 6000,
            "report": ["state": .string(state), "problems": .array(problems)],
        ]
    }

    @Test("a report is current within 15 minutes of the reader's clock, either way")
    func current() throws {
        let status = try #require(try list([entry()]).statuses["A-1"])
        #expect(status.isCurrent(at: 6900))
        #expect(!status.isCurrent(at: 6901))
        #expect(status.isCurrent(at: 5100))
        #expect(!status.isCurrent(at: 5099))
    }

    @Test("an unknown state says nothing; an unknown problem is one all the same")
    func unknownNames() throws {
        let unknown = try #require(try list([entry(state: "dreaming")]).statuses["A-1"])
        #expect(unknown.isCurrent(at: 6000))
        #expect(unknown.report(at: 6000) == nil)
        let problem = try #require(try list([entry(problems: ["feedline-eaten"])]).statuses["A-1"]?.report(at: 6000))
        #expect(problem.problems == ["feedline-eaten"])
        #expect(problem.isPartlyWorking)
    }

    @Test("an entry the post office's own list does not name is ignored")
    func unlisted() throws {
        #expect(try list([entry(), entry("B-1")]).statuses.keys.sorted() == ["A-1"])
    }

    @Test("a post office without the status list answers 404: none to give; any other failure is one")
    func notOffered() async throws {
        struct Answering: HTTPTransport {
            let status: Int
            func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
                HTTPResponse(status: status)
            }
        }
        let without = OfficeClient(baseURL: radiopostAPI, transport: Answering(status: 404))
        #expect(try await without.gatewayStatus(acceptedKeys: [:], listed: []) == nil)
        let failing = OfficeClient(baseURL: radiopostAPI, transport: Answering(status: 500))
        await #expect(throws: OfficeError.self) {
            _ = try await failing.gatewayStatus(acceptedKeys: [:], listed: [])
        }
    }
}
