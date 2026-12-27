// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostModem

/// RP-4 §3 to §5 and RP-3 §1, the host's side of `rpmi-conversations.json`: given the adapter's lines
/// of session-01 over RPMI, a host and its carrier write the host's lines, as the vector says, on
/// each station's connection.
@Suite("RP-4 session-01 over RPMI, host side")
struct HostReplayTests {
    private static let sessionName = "session-01 over RPMI"

    private func conversation() throws -> RPMIVectors.Conversation {
        let found = try RPMIVectors.conversations().first { $0.name == Self.sessionName }
        return try #require(found)
    }

    /// The host lines of one station: setup by the builder, `send` and `disconnect` by the carrier.
    private func replay(
        station: String, side: TranscriptEngine.Side, call: RPMIIdentifier?
    ) throws -> (carrier: Carrier<TranscriptEngine>, sessionEvents: [Int]) {
        var builder = RPMIRequestBuilder()
        var carrier = Carrier(engine: try TranscriptEngine.session("session-01", side: side), call: call)
        var owed: [RPMIRequest] = []
        var sessionEvents: [Int] = []
        for case let step in try conversation().steps {
            switch step {
            case .toAdapter(let name, _, let message) where name == station:
                let request = try hostRequest(message, owed: &owed)
                let written = builder.message(for: request).message.comparable
                #expect(written == message.removing(members: textMember), "a host line: \(message)")
            case .toHost(let name, _, let message) where name == station:
                let event = try RPMIEvent(message: RPMIMessage(members: message.objectValue ?? [:]))
                #expect(event.message.comparable == message.removing(members: textMember), "read and written back: \(message)")
                let step = carrier.handle(event)
                owed.append(contentsOf: step.requests)
                sessionEvents.append(contentsOf: step.sessionEvents)
            default:
                break
            }
        }
        #expect(owed.isEmpty, "the carrier wrote nothing the vector lacks")
        return (carrier, sessionEvents)
    }

    /// The request the vector's host line stands for: the carrier's next, for a `send` or a
    /// `disconnect`; the program's own setup otherwise.
    private func hostRequest(_ message: JSONValue, owed: inout [RPMIRequest]) throws -> RPMIRequest {
        let parsed = try #require(try RPMIRequestMessage(message: RPMIMessage(members: message.objectValue ?? [:])))
        switch parsed.request {
        case .send, .disconnect:
            #expect(!owed.isEmpty, "the carrier owes a \(parsed.request.op)")
            return owed.isEmpty ? parsed.request : owed.removeFirst()
        default:
            return parsed.request
        }
    }

    @Test("the client calls the gateway, and carries session-01: five transmissions, then hangs up")
    func client() throws {
        let (carrier, taken) = try replay(station: "KK4ODA", side: .client, call: 3)
        #expect(carrier.ending == .disconnected(.local))
        #expect(carrier.engine.matched)
        #expect(carrier.engine.lost)
        #expect(taken == [2, 4])
    }

    @Test("the gateway answers, and carries session-01: five transmissions, then the caller hangs up")
    func gateway() throws {
        let (carrier, taken) = try replay(station: "N1CALL-10", side: .gateway, call: nil)
        #expect(carrier.ending == .disconnected(.remote))
        #expect(carrier.engine.matched)
        #expect(taken == [1, 3, 5])
    }

    @Test("a transmission's `ref` is `t` and its number: the caller's odd, the called station's even (RP-3 §5.7)")
    func references() {
        #expect(Carrier<TranscriptEngine>.reference(forTransmission: 1) == "t1")
        #expect(Carrier<TranscriptEngine>.reference(forTransmission: 12) == "t12")
    }

    @Test("RP-3's engines are link engines")
    func sessionEnginesConform() {
        func isLinkEngine<Engine: LinkEngine>(_: Engine.Type) {}
        isLinkEngine(CallerEngine.self)
        isLinkEngine(CalledEngine.self)
    }
}
