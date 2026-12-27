// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
@testable import RadioPostKit
import RadioPostVectors

@Suite("RP-3 §2, §4, §5 PDUs and framing")
struct PDUTests {
    private struct Case: CustomTestStringConvertible {
        let name: String
        let diagnostic: String
        let pduHex: String
        let frameHex: String

        var testDescription: String { name }
    }

    private static func cases() throws -> [Case] {
        let root = try VectorLoader.json(named: "pdus") as! [String: Any]
        return (root["pdus"] as! [[String: Any]]).map {
            Case(
                name: $0["name"] as! String,
                diagnostic: $0["diagnostic"] as! String,
                pduHex: $0["pdu_hex"] as! String,
                frameHex: $0["frame_hex"] as! String
            )
        }
    }

    @Test("from its diagnostic notation an encoder makes pdu_hex, framed as frame_hex", arguments: try PDUTests.cases())
    private func encodesAndFrames(_ example: Case) throws {
        let value = try DiagnosticParser.parse(example.diagnostic)
        #expect(CBOR.encode(value).lowercaseHex == example.pduHex)
        let pdu = try PDU(cbor: value)
        #expect(pdu.encoded.lowercaseHex == example.pduHex)
        #expect(try Framing.frame(pdu).lowercaseHex == example.frameHex)
    }

    @Test("a frame decodes to the PDU and encodes again", arguments: try PDUTests.cases())
    private func unframesAndEncodesAgain(_ example: Case) throws {
        let frame = try #require(Data(hexString: example.frameHex))
        let pdu = try Framing.unframe(frame)
        #expect(pdu.encoded.lowercaseHex == example.pduHex)
        #expect(try Framing.frame(pdu) == frame)
    }

    @Test("bytes in any pieces come out as the same PDUs", arguments: try PDUTests.cases())
    private func deframesOneByteAtATime(_ example: Case) throws {
        let frame = try #require(Data(hexString: example.frameHex))
        var deframer = Deframer()
        for (offset, byte) in frame.enumerated() {
            deframer.push(Data([byte]))
            let next = deframer.next(maxPDU: Framing.largestPDU)
            if offset + 1 < frame.count {
                #expect(next == nil)
            } else {
                #expect(try next?.get().encoded.lowercaseHex == example.pduHex)
            }
        }
        #expect(deframer.heldByteCount == 0)
    }

    /// `APPLY` and `APPLIED` are in applications-radio.json (ApplicantTests).
    @Test("each type in the vectors is a type RP-3 defines")
    func everyTypeIsKnown() throws {
        let types = try Self.cases().map { try PDU(cbor: DiagnosticParser.parse($0.diagnostic)).type }
        #expect(Set(types) == Set(PDUType.allCases).subtracting([.proof, .apply, .applied]))
    }

    @Test("typed PDUs make the vectors' bytes")
    func typedPDUsMakeTheVectors() throws {
        for example in try Self.cases() {
            let pdu = try Framing.unframe(try #require(Data(hexString: example.frameHex)))
            let rebuilt = try #require(Self.rebuilt(pdu), Comment(rawValue: example.name))
            #expect(rebuilt.encoded.lowercaseHex == example.pduHex, Comment(rawValue: example.name))
        }
    }

    /// A PDU made again through the typed constructors, from what it says.
    private static func rebuilt(_ pdu: PDU) -> PDU? {
        switch pdu.type {
        case .hello: hello(from: pdu)
        case .welcome: welcome(from: pdu)
        case .auth: PDU.auth(signature: pdu[1]!.dataValue!)
        case .msg:
            PDU.msg(
                id: ContentID(bytes: pdu[1]!.dataValue!)!, offset: pdu[2]!.uint!, total: pdu[3]!.uint!,
                data: pdu[4]!.dataValue!, serial: pdu[5]?.uint
            )
        case .receipt:
            PDU.receipt(
                complete: pdu.contentIDs(1),
                partial: pdu.idPairs(2).map { PartialReference(id: $0.id, offset: $0.value) },
                failed: pdu.idPairs(3).map { Decline(id: $0.id, code: ErrorCode(wire: $0.value)) }
            )
        case .request:
            PDU.request(
                send: pdu[1]?.arrayValue?.compactMap(\.uint) ?? [],
                files: (pdu[2]?.arrayValue ?? []).map {
                    HeldFileRequest(serial: $0.arrayValue![0].uint!, ref: $0.arrayValue![1].dataValue!)
                },
                more: pdu[3]?.boolValue ?? false,
                ids: pdu.contentIDs(4)
            )
        case .done: PDU.done
        case .error:
            PDU.error(
                code: ErrorCode(wire: pdu[1]!.uint!), text: pdu[2]?.stringValue,
                id: pdu[3]?.dataValue.flatMap { ContentID(bytes: $0) }, fatal: pdu[4]?.boolValue
            )
        case .credential: PDU.credential(pdu[1]!.dataValue!)
        case .notice: PDU.notice(pdu[1]!.stringValue!)
        case .proof, .apply, .applied: nil
        }
    }

    private static func hello(from pdu: PDU) -> PDU {
        let versions = pdu[1]!.arrayValue!.map { $0.uint! }
        return PDU.hello(HelloFields(
            versions: versions[0]...versions[1],
            role: HelloFields.Role(rawValue: pdu[2]!.uint!)!,
            address: pdu[3]!.stringValue!, operatorCallsign: pdu[4]!.stringValue!, gateway: pdu[5]!.stringValue!,
            time: pdu[6]!.uint!, nonce: pdu[7]!.dataValue!,
            offers: pdu[8]!.arrayValue!.map { Offer(cbor: $0)! },
            cursor: pdu[9]!.uint!, auto: pdu[10]!.uint!,
            partials: pdu.idPairs(11).map { PartialReference(id: $0.id, offset: $0.value) },
            caps: pdu[12].map { Caps(cbor: $0) },
            credential: pdu[13]?.dataValue, credentialHash: pdu[14]?.dataValue, signature: pdu[15]?.dataValue
        ))
    }

    private static func welcome(from pdu: PDU) -> PDU {
        PDU.welcome(WelcomeFields(
            version: pdu[1]!.uint!, session: pdu[2]!.dataValue!,
            status: WelcomeFields.Status(rawValue: pdu[3]!.uint!)!,
            challenge: pdu[4]?.dataValue,
            accept: pdu.idPairs(5).map { PartialReference(id: $0.id, offset: $0.value) },
            decline: pdu.idPairs(6).map { Decline(id: $0.id, code: ErrorCode(wire: $0.value)) },
            waiting: (pdu[7]?.arrayValue ?? []).map { WaitingEntry(cbor: $0)! },
            more: pdu[8]?.uint ?? 0, caps: pdu[9].map { Caps(cbor: $0) },
            time: pdu[10]!.uint!, online: pdu[11]!.boolValue!, cached: pdu[12]!.boolValue!,
            credential: pdu[13]?.dataValue, signature: pdu[15]?.dataValue
        ))
    }

    // MARK: - Frames that must be refused

    private struct Invalid: CustomTestStringConvertible {
        let why: String
        let frameHex: String
        let maxPDU: Int
        let expect: ErrorCode

        var testDescription: String { why }
    }

    private static func invalidFrames() throws -> [Invalid] {
        let root = try VectorLoader.json(named: "pdus") as! [String: Any]
        return (root["invalid"] as! [[String: Any]]).map {
            Invalid(
                why: $0["why"] as! String,
                frameHex: $0["frame_hex"] as! String,
                maxPDU: ($0["max_pdu"] as? Int) ?? Framing.largestPDU,
                expect: ErrorCode(name: $0["expect"] as! String)!
            )
        }
    }

    @Test("every invalid frame is answered with the vector's error", arguments: try PDUTests.invalidFrames())
    private func refusesInvalidFrames(_ example: Invalid) throws {
        var deframer = Deframer()
        deframer.push(try #require(Data(hexString: example.frameHex)))
        let next = deframer.next(maxPDU: example.maxPDU)
        guard case .failure(let code)? = next else {
            Issue.record("accepted \(example.why)")
            return
        }
        #expect(code == example.expect)
    }

    @Test("a frame over max_pdu is refused from its length, before the PDU arrives")
    func tooLargeFromTheLength() {
        var deframer = Deframer()
        deframer.push(Data([0x04, 0x01, 0xA1]))
        let next = deframer.next(maxPDU: 1024)
        #expect(next.map { if case .failure(.tooLarge) = $0 { true } else { false } } == true)
    }

    @Test("a frame of length 0 is malformed")
    func zeroLengthIsMalformed() {
        #expect(throws: ErrorCode.malformed) { try Framing.unframe(Data([0x00, 0x00])) }
    }

    @Test("a length that is not the frame's is malformed")
    func lengthMismatchIsMalformed() {
        #expect(throws: ErrorCode.malformed) { try Framing.unframe(Data([0x00, 0x02, 0xA1, 0x00, 0x07])) }
        #expect(throws: ErrorCode.malformed) { try Framing.unframe(Data([0x00])) }
    }

    @Test("a PDU that is not a map, or has no type, is malformed")
    func notAPDUIsMalformed() {
        #expect(throws: ErrorCode.malformed) { try PDU(cbor: .array([1, 2])) }
        #expect(throws: ErrorCode.malformed) { try PDU(cbor: [1: 2]) }
        #expect(throws: ErrorCode.malformed) { try PDU(cbor: [0: "hello"]) }
    }

    @Test("types 14 to 63 are reserved, and 64 up for experiments: neither is a type to take")
    func reservedTypesAreUnknown() {
        #expect(throws: ErrorCode.malformed) { try PDU(cbor: [0: 14]) }
        #expect(throws: ErrorCode.malformed) { try PDU(cbor: [0: 64]) }
    }

    @Test("a PDU over 65 535 bytes cannot be framed")
    func frameTooLarge() {
        let pdu = PDU.msg(
            id: ContentID(bytes: Data(repeating: 1, count: 12))!, offset: 0, total: 70_000,
            data: Data(repeating: 0, count: 70_000)
        )
        #expect(throws: ErrorCode.tooLarge) { try Framing.frame(pdu) }
    }

    @Test("two frames in one delivery come out one after the other")
    func twoFramesInOneDelivery() throws {
        var deframer = Deframer()
        deframer.push(try Framing.frame(.done) + Framing.frame(.notice("hi")))
        #expect(try deframer.next(maxPDU: 1024)?.get().type == .done)
        #expect(try deframer.next(maxPDU: 1024)?.get().type == .notice)
        #expect(deframer.next(maxPDU: 1024) == nil)
    }

    private struct SubjectCase: CustomTestStringConvertible {
        let what: String
        let subject: String
        let cut: String

        var testDescription: String { what }
    }

    private static func subjectCases() throws -> [SubjectCase] {
        let root = try VectorLoader.json(named: "pdus") as! [String: Any]
        return (root["subjects"] as! [[String: Any]]).map {
            SubjectCase(
                what: $0["what"] as! String,
                subject: $0["subject"] as! String,
                cut: $0["cut"] as! String
            )
        }
    }

    @Test("a waiting subject is cut between Unicode scalar values (RP-3 §5.2)", arguments: try PDUTests.subjectCases())
    private func subjectsMatchVectors(_ example: SubjectCase) {
        #expect(WaitingEntry.cutSubject(example.subject) == example.cut)
    }
}
