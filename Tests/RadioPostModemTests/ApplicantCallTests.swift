// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostModem
import RadioPostVectors
import Testing

/// RP-3 §5.11 over RP-4: an applicant calls a gateway through a modem, as the program would.
@Suite("RP-3 applying by radio, over a loopback link")
struct ApplicantCallTests {
    /// A gateway that answers whatever `APPLY` it is sent with one of the vectors' `APPLIED`.
    private struct ScriptedGateway: LinkEngine {
        let answer: Data
        private(set) var heard: PDU?
        private var stream = Deframer()
        private var due: Data?

        init(answer: Data) { self.answer = answer }

        var isOver: Bool { heard != nil && due == nil }
        mutating func opening() throws -> Data? { nil }
        mutating func receive(_ bytes: Data) -> [Bool] {
            stream.push(bytes)
            guard case .success(let pdu)? = stream.next(maxPDU: Framing.minimumMaxPDU) else { return [] }
            heard = pdu
            due = answer
            return [true]
        }
        mutating func transmit() -> Data? {
            defer { due = nil }
            return due
        }
        mutating func linkLost() -> [Bool] { [] }
    }

    private func frame(_ name: String) throws -> Data {
        let root = try VectorLoader.json(named: "applications-radio") as! [String: Any]
        let entry = try #require((root["pdus"] as! [[String: Any]]).first { $0["name"] as? String == name })
        return try #require(Data(hexString: entry["frame_hex"] as! String))
    }

    private func ruth() throws -> Ed25519.PrivateKeySigner {
        let root = try VectorLoader.json(named: "keys") as! [String: Any]
        let key = try #require((root["keys"] as! [[String: Any]]).first { $0["label"] as? String == "device:ruth" })
        let seed = try #require(Data(hexString: key["seed_hex"] as! String))
        return try Ed25519.PrivateKeySigner(seed: seed)
    }

    private func host(_ channel: LoopbackChannel, station: String) async throws -> ModemHost {
        let connection = try #require(await channel.attach(station: station, host: station))
        let host = ModemHost(adapter: connection)
        try await host.hello(app: "RadioPost test")
        try await host.setCallsigns([station])
        return host
    }

    @Test("one APPLY out, one APPLIED in, and the caller hangs up", .timeLimit(.minutes(1)))
    func approved() async throws {
        let channel = LoopbackChannel()
        let caps = RPMICaps(bandwidths: [2300], delivery: true)
        await channel.addStation("N7CALL", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "c"))
        await channel.addStation("KK4ODA-1", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "g"))
        let gateway = try await host(channel, station: "KK4ODA-1")
        try await gateway.listen(true)
        let client = try await host(channel, station: "N7CALL")
        let scripted = ScriptedGateway(answer: try frame("APPLIED, approved"))
        let answering = Task { try await gateway.carry(Carrier(engine: scripted)) }

        let signer = try ruth()
        let application = RadioApplication(
            address: "ruth@radiopost.org", operatorCallsign: "N7CALL", applicant: .named("Ruth Bell"), signer: signer
        )
        let engine = ApplicantEngine(request: .new(application), gateway: "KK4ODA-1", callsign: "N7CALL")
        _ = try await client.connect(remote: "KK4ODA-1", bandwidth: 2300)
        let (events, told) = AsyncStream.makeStream(of: ApplicantEvent.self)
        let called = try await client.carry(Carrier(engine: engine)) { told.yield($0) }
        told.finish()
        let answered = try await answering.value

        #expect(called.ending == .disconnected(.local))
        #expect(answered.ending == .disconnected(.remote))
        #expect(answered.engine.heard?.type == .apply)
        var came: [ApplicantEvent] = []
        for await event in events { came.append(event) }
        guard case .applied(let answer)? = came.first, came.count == 1 else {
            Issue.record("\(came)")
            return
        }
        let found = try answer.unconfirmed(
            device: signer.publicKey, address: "ruth@radiopost.org", operatorCallsign: "N7CALL", at: answer.time
        )
        #expect(found?.fingerprint == "fbbd 5f5c 4b59 770c")
    }
}
