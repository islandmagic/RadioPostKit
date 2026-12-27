// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostVectors
import Testing
@testable import RadioPostKit

@Suite("RP-3 §5.11, §5.12 applying by radio (vectors/applications-radio.json)")
struct ApplicantTests {
    private let world: SessionWorld
    private let root: [String: Any]

    init() throws {
        world = try SessionWorld()
        root = try VectorLoader.json(named: "applications-radio") as! [String: Any]
    }

    private static let gateway = "KK4ODA-1"

    private func entry(_ name: String) throws -> [String: Any] {
        try #require((root["pdus"] as! [[String: Any]]).first { $0["name"] as? String == name })
    }

    private func frame(_ name: String) throws -> Data {
        try #require(Data(hexString: try entry(name)["frame_hex"] as! String))
    }

    private func pdu(_ name: String) throws -> PDU {
        try Framing.unframe(try frame(name))
    }

    /// Ruth's application, signed as the vector's.
    private func ruth(address: String = "ruth@radiopost.org") throws -> RadioApplication {
        let signature = try #require(try pdu("APPLY, a new application").data(ApplyKey.signature))
        return RadioApplication(
            address: address, operatorCallsign: "N7CALL", applicant: .named("Ruth Bell"),
            signer: try world.replaySigner("device:ruth", signatures: [signature])
        )
    }

    private func engine(_ request: ApplicantEngine.Request, callsign: String = "N7CALL") -> ApplicantEngine {
        ApplicantEngine(request: request, gateway: Self.gateway, callsign: callsign)
    }

    private func answer(_ frame: Data) throws -> RadioApplicationAnswer {
        var engine = engine(.new(try ruth()))
        guard case .applied(let answer)? = engine.receive(frame).first else { throw VectorError.badShape("not applied") }
        return answer
    }

    @Test("every PDU is its bytes, framed")
    func pdus() throws {
        let entries = root["pdus"] as! [[String: Any]]
        #expect(entries.count == 6)
        for entry in entries {
            let name = Comment(rawValue: entry["name"] as! String)
            let pdu = try PDU(cbor: DiagnosticParser.parse(entry["diagnostic"] as! String))
            #expect(pdu.encoded.lowercaseHex == entry["pdu_hex"] as? String, name)
            #expect(try Framing.frame(pdu).lowercaseHex == entry["frame_hex"] as? String, name)
        }
    }

    @Test("a code's tag; the code counts in capitals (RP-5 §6.11)")
    func tags() throws {
        let tags = root["tags"] as! [[String: Any]]
        #expect(tags.count == 3)
        for entry in tags {
            let code = entry["code"] as! String
            for typed in [code, code.lowercased()] {
                let tag = RadioApplication.tag(
                    code: typed,
                    device: try #require(Data(hexString: entry["device_hex"] as! String)),
                    address: entry["address"] as! String,
                    operatorCallsign: entry["operator"] as! String
                )
                #expect(tag.lowercaseHex == entry["tag_hex"] as? String)
            }
        }
    }

    @Test("a new application, the address in lowercase as every sender writes it (RP-0 §6.2)")
    func applies() throws {
        #expect(try engine(.new(try ruth())).apply() == (try frame("APPLY, a new application")))
        #expect(try engine(.new(try ruth(address: "Ruth@RadioPost.org"))).apply() == (try frame("APPLY, a new application")))
    }

    @Test("an application with a code sends its tag, never the code")
    func appliesWithCode() throws {
        let expected = try pdu("APPLY, with a code's tag")
        let application = RadioApplication(
            address: "lena@radiopost.org", operatorCallsign: "N6CALL", applicant: .code("VGG8-7YE5"),
            signer: try world.replaySigner("device:lena", signatures: [try #require(expected.data(ApplyKey.signature))])
        )
        let written = try engine(.new(application), callsign: "N6CALL").apply()
        #expect(written == (try frame("APPLY, with a code's tag")))
        #expect(written.range(of: Data("VGG8".utf8)) == nil)
    }

    @Test("asking after an application needs only its ID")
    func asks() throws {
        let pending = try answer(try frame("APPLIED, pending"))
        #expect(try engine(.status(of: pending.application)).apply() == (try frame("APPLY, asking after an application")))
        #expect(pending.application.text == "ap_62CHFQFl-EAMwn5t3dpuxQ")
        #expect(ApplicationID(text: pending.application.text) == pending.application)
        #expect(ApplicationID(text: "62CHFQFl-EAMwn5t3dpuxQ") == nil)
        #expect(ApplicationID(text: "ap_62CH") == nil)
    }

    @Test("a pending answer, whatever pieces it comes in; then the call is over")
    func pending() throws {
        var engine = engine(.new(try ruth()))
        var events: [ApplicantEvent] = []
        for byte in try frame("APPLIED, pending") {
            #expect(!engine.isOver)
            events += engine.receive(Data([byte]))
        }
        #expect(engine.isOver)
        guard case .applied(let answer)? = events.first, events.count == 1 else {
            Issue.record("\(events)")
            return
        }
        #expect(answer.status == .pending(expires: 1_797_086_430))
        #expect(answer.api == "https://po.radiopost.org/rp/v1")
        #expect(answer.time == 1_794_494_431)
        #expect(answer.keys.count == 1)
        #expect(try answer.unconfirmed(device: Data(), address: "", operatorCallsign: "", at: 0) == nil)
        // Nothing more is taken, and a link that goes now broke nothing.
        #expect(engine.receive(try frame("APPLIED, pending")).isEmpty)
        #expect(engine.linkBroken().isEmpty)
    }

    @Test("an approved credential is checked, and waits for the user to compare the fingerprint")
    func approved() throws {
        let answer = try answer(try frame("APPLIED, approved"))
        let device = try world.signer("device:ruth").publicKey
        let found = try answer.unconfirmed(
            device: device, address: "Ruth@radiopost.org", operatorCallsign: "N7CALL", at: answer.time
        )
        #expect(found?.fingerprint == "fbbd 5f5c 4b59 770c")
        #expect(found?.credential.body.address == "ruth@radiopost.org")
    }

    @Test("a credential for another device, account or callsign, expired, or by a key not handed over is refused")
    func approvedButWrong() throws {
        let answer = try answer(try frame("APPLIED, approved"))
        let device = try world.signer("device:ruth").publicKey
        func check(
            _ answer: RadioApplicationAnswer,
            device: Data,
            address: String = "ruth@radiopost.org",
            callsign: String = "N7CALL",
            at now: UInt64? = nil
        ) throws(ErrorCode) {
            _ = try answer.unconfirmed(
                device: device, address: address, operatorCallsign: callsign, at: now ?? answer.time
            )
        }
        let another = try world.signer("device:lena").publicKey
        #expect(throws: ErrorCode.notAuthorized) { try check(answer, device: another) }
        #expect(throws: ErrorCode.notAuthorized) { try check(answer, device: device, address: "lena@radiopost.org") }
        #expect(throws: ErrorCode.notAuthorized) { try check(answer, device: device, callsign: "N6CALL") }
        #expect(throws: ErrorCode.credentialExpired) { try check(answer, device: device, at: 1_900_000_000) }
        var forged = answer
        forged.keys = [another]
        #expect(throws: ErrorCode.credentialInvalid) { try check(forged, device: device) }
        forged.keys = []
        #expect(throws: ErrorCode.credentialInvalid) { try check(forged, device: device) }
    }

    @Test("a refusal keeps its code and text; malformed says the gateway takes no applications")
    func refusals() throws {
        var refused = engine(.new(try ruth()))
        let busy = try Framing.frame(.error(code: .busy, text: "four an hour"))
        #expect(refused.receive(busy) == [.refused(.busy, text: "four an hour")])
        #expect(refused.isOver)
        var older = engine(.new(try ruth()))
        #expect(older.receive(try Framing.frame(.error(code: .malformed))) == [.notTaken(text: nil)])
    }

    @Test("an answer RP-3 does not define is not taken for one")
    func unreadable() throws {
        let approved = try pdu("APPLIED, approved")
        let pending = try pdu("APPLIED, pending")
        let wrong: [PDU] = [
            .done,
            approved.setting(AppliedKey.credential, to: nil),
            approved.setting(AppliedKey.credential, to: [1]),
            pending.setting(AppliedKey.status, to: 4),
            pending.setting(AppliedKey.expires, to: nil),
            pending.setting(AppliedKey.application, to: .bytes(Data(count: 15))),
            pending.setting(AppliedKey.keys, to: [.bytes(Data(count: 31))]),
            pending.setting(AppliedKey.keys, to: nil),
            pending.setting(AppliedKey.text, to: 1),
            pending.setting(AppliedKey.time, to: nil),
        ]
        for pdu in wrong {
            var engine = engine(.new(try ruth()))
            #expect(engine.receive(try Framing.frame(pdu)) == [.unreadable])
        }
        var long = engine(.new(try ruth()))
        #expect(long.receive(Data([0xFF, 0xFF])) == [.unreadable])
        // A key a later version adds does no harm.
        #expect(try answer(try Framing.frame(pending.setting(9, to: true))).status == .pending(expires: 1_797_086_430))
    }

    @Test("a link that goes before the answer is broken, once")
    func broken() throws {
        var engine = engine(.new(try ruth()))
        #expect(engine.linkBroken() == [.broken])
        #expect(engine.isOver)
        #expect(engine.linkBroken().isEmpty)
    }

    @Test("a client's station called with APPLY answers malformed: it takes no applications (RP-3 §5.11)")
    func stationCalled() throws {
        var station = CalledEngine(config: CalledConfig(
            credential: world.credential("ana"),
            signer: try world.signer("device:ana"),
            time: 1_794_494_430,
            sessionID: Data(count: 8),
            challenge: Data(count: 16),
            trust: StationTrust(postOffices: world.postOffices)
        ))
        #expect(station.receive(try frame("APPLY, a new application")).contains(.refused(.malformed)))
        let reply = station.transmit()
        var engine = engine(.new(try ruth()))
        #expect(engine.receive(try #require(reply)) == [.notTaken(text: nil)])
    }
}
