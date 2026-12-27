// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §6.6 station-to-station reports (vectors/direct.json)")
struct DirectTests {
    private func cases() throws -> [[String: Any]] {
        (try VectorLoader.json(named: "direct") as! [String: Any])["cases"] as! [[String: Any]]
    }

    /// The report goes out as the vector's `session`, and the post office's `expect` is read as what
    /// the vector says.
    private func exchange(for entry: [String: Any]) throws -> Exchange {
        let answer: [String: Any] = ["sessions": [entry["expect"]!]]
        let request: [String: Any] = [
            "method": "POST", "path": "/direct", "authorization": "Bearer tok_test",
            "body": ["sessions": [entry["session"]!]],
        ]
        let entry: [String: Any] = [
            "at": 1794256805, "who": entry["by"]!, "request": request,
            "response": ["status": 200, "body": answer],
        ]
        let built = try Exchange(entry)
        return try #require(built)
    }

    @Test("the report of each case is the session as the vector writes it, and its answer is read")
    func everyCase() async throws {
        let world = try OfficeWorld()
        for entry in try cases() {
            let what = entry["what"] as! String
            var replayer = Replayer(world: world)
            try await replayer.play([try exchange(for: entry)])
            #expect(replayer.replayed == [.direct: 1], Comment(rawValue: what))
        }
    }

    @Test("a report built from a session's events carries its proofs, the delivered and the received")
    func fromEvents() async throws {
        let session = try JSONValue(vector: (try cases())[0]["session"]!)
        let template = directReport(session)

        func message(_ reported: ReportedMessage) throws -> Message {
            try AirForm.decode(reported.air)
        }
        let sent = try #require(template.sent.first)
        let received = try #require(template.received.first)
        let outgoing = OutgoingMessage(message: try message(sent), compression: .none)
        #expect(outgoing.air == sent.air)
        #expect(outgoing.id == sent.id)

        let events: [SessionEvent] = [
            .welcome(online: false),
            .received(serial: nil, message: try message(received), air: received.air),
            .delivered(sent.id),
            .stationProved(try #require(Credential(bytes: template.theirs.credential)).body),
            .end,
        ]
        let report = DirectSessionReport(
            role: .caller,
            proofs: SessionProofs(started: template.started, mine: template.mine, theirs: template.theirs),
            outgoing: [outgoing],
            events: events
        )
        #expect(report == template)

        // And as sent: the same JSON as the vector.
        let transport = ReplayTransport([try exchange(for: try cases()[0])])
        let login = LoginToken(token: "tok_test", expires: 0, address: "", operatorCallsign: "", flags: [])
        let office = OfficeSession(client: OfficeClient(baseURL: radiopostAPI, transport: transport), login: login)
        let outcomes = try await office.reportDirect([report])
        #expect(await transport.mismatches.isEmpty)
        #expect(outcomes.count == 1)
        guard case .results(let results) = outcomes[0] else {
            Issue.record("expected results")
            return
        }
        #expect(results.map(\.status) == [.accepted, .accepted])
        #expect(results.first?.sentOn == ["maria@example.com"])
        #expect(results.last?.serial == 422)
    }

    @Test("a message that was not delivered is not reported as sent")
    func undelivered() throws {
        let template = directReport(try JSONValue(vector: (try cases())[0]["session"]!))
        let outgoing = OutgoingMessage(message: try AirForm.decode(try #require(template.sent.first).air))
        let report = DirectSessionReport(
            role: .caller,
            proofs: SessionProofs(started: template.started, mine: template.mine, theirs: template.theirs),
            outgoing: [outgoing],
            events: [.notTaken(id: outgoing.id, code: .alreadyHave)]
        )
        #expect(report.sent.isEmpty)
        #expect(report.received.isEmpty)
    }

    @Test("a reported message's ID is its air form's own (RP-2 §3)")
    func idFromAir() throws {
        let template = directReport(try JSONValue(vector: (try cases())[0]["session"]!))
        for reported in template.sent + template.received {
            #expect(try ReportedMessage(air: reported.air) == reported)
        }
        #expect(throws: (any Error).self) { _ = try ReportedMessage(air: Data([0x00, 0x01])) }
    }

    @Test("the answer must have one entry per session")
    func answerCount() async throws {
        struct Answering: HTTPTransport {
            func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
                HTTPResponse(status: 200, body: Data(#"{"sessions": []}"#.utf8))
            }
        }
        let template = directReport(try JSONValue(vector: (try cases())[0]["session"]!))
        let login = LoginToken(token: "t", expires: 0, address: "", operatorCallsign: "", flags: [])
        let office = OfficeSession(client: OfficeClient(baseURL: radiopostAPI, transport: Answering()), login: login)
        await #expect(throws: OfficeError.self) { _ = try await office.reportDirect([template]) }
    }
}
