// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-2 §2–§4 messages")
struct MessageTests {
    private static let names: [String] = (try? MessageVectorSupport.entries().map(\.name)) ?? []

    @Test("the vectors are loaded")
    func loaded() {
        #expect(Self.names.count == 24)
    }

    @Test("fields encode to canonical_hex (RP-2 §2)", arguments: names)
    func canonicalEncoding(name: String) throws {
        let entry = try MessageVectorSupport.entry(named: name)
        let message = try MessageVectorSupport.message(entry)
        #expect(message.canonicalEncoding.lowercaseHex == entry.canonicalHex)
    }

    @Test("content ID is SHA-256 truncated to 12 bytes (RP-2 §3)", arguments: names)
    func contentID(name: String) throws {
        let entry = try MessageVectorSupport.entry(named: name)
        let message = try MessageVectorSupport.message(entry)
        #expect(message.contentID.bytes.lowercaseHex == entry.contentIDHex)
        #expect(message.contentID.text == entry.contentIDText)
        #expect(ContentID(text: entry.contentIDText)?.bytes.lowercaseHex == entry.contentIDHex)
    }

    @Test("canonical bytes decode and encode again unchanged, unknown keys kept (RP-2 §2, §3)", arguments: names)
    func roundTrip(name: String) throws {
        let entry = try MessageVectorSupport.entry(named: name)
        let bytes = try #require(Data(hexString: entry.canonicalHex))
        let message = try Message(canonicalEncoding: bytes)
        #expect(message.canonicalEncoding == bytes)
        #expect(message == (try MessageVectorSupport.message(entry)))
    }

    @Test("every air form decodes to canonical_hex (RP-2 §4)", arguments: names)
    func airForms(name: String) throws {
        let entry = try MessageVectorSupport.entry(named: name)
        let canonical = try #require(Data(hexString: entry.canonicalHex))
        for air in entry.air {
            let compression = try #require(AirForm.Compression(rawValue: UInt8(air["compression"] as! Int)))
            let bytes = try #require(Data(hexString: air["hex"] as! String))
            #expect(try AirForm.canonicalEncoding(of: bytes) == canonical, Comment(rawValue: entry.name))
            #expect(try AirForm.decode(bytes).contentID.bytes.lowercaseHex == entry.contentIDHex)
            if air["exact"] as! Bool {
                #expect(
                    AirForm.encode(canonicalEncoding: canonical, compression: compression) == bytes,
                    Comment(rawValue: entry.name)
                )
            }
        }
    }

    @Test("our DEFLATE air form inflates to the canonical encoding (RP-2 §4)", arguments: names)
    func deflateRoundTrip(name: String) throws {
        let entry = try MessageVectorSupport.entry(named: name)
        let canonical = try #require(Data(hexString: entry.canonicalHex))
        let air = AirForm.encode(canonicalEncoding: canonical, compression: .deflate)
        #expect(air.first == 1)
        #expect(try AirForm.canonicalEncoding(of: air) == canonical)
        #expect(AirForm.smallest(canonicalEncoding: canonical).count <= canonical.count + 1)
    }

    @Test("invalid air forms are refused with their expect (RP-2 §2–§5)")
    func invalidAirForms() throws {
        let invalid = try MessageVectorSupport.root()["invalid"] as! [[String: Any]]
        #expect(!invalid.isEmpty)
        for item in invalid {
            let why = item["why"] as! String
            let bytes = try #require(Data(hexString: item["air_hex"] as! String))
            let expect = try #require(ErrorCode(name: item["expect"] as! String))
            let error = #expect(throws: MessageError.self, Comment(rawValue: why)) {
                try AirForm.decode(bytes)
            }
            #expect(error?.code == expect, Comment(rawValue: why))
        }
    }

    @Test("taken air forms decode as they are (RP-2 §2)")
    func takenAirForms() throws {
        let taken = try MessageVectorSupport.root()["taken"] as! [[String: Any]]
        #expect(!taken.isEmpty)
        for item in taken {
            let why = item["why"] as! String
            let bytes = try #require(Data(hexString: item["air_hex"] as! String))
            let message = try AirForm.decode(bytes)
            #expect(
                message.contentID.bytes.lowercaseHex == (item["content_id_hex"] as! String),
                Comment(rawValue: why)
            )
        }
    }

    @Test("invalid content ID texts are not IDs (RP-0 §6.3)")
    func invalidIDs() throws {
        let invalid = try MessageVectorSupport.root()["invalid_ids"] as! [[String: Any]]
        #expect(!invalid.isEmpty)
        for item in invalid {
            let text = item["text"] as! String
            #expect(ContentID(text: text) == nil, Comment(rawValue: item["why"] as! String))
        }
    }

    @Test("an empty air form and a cut DEFLATE stream are malformed; oversize inflate is too-large")
    func moreMalformed() throws {
        #expect(throws: MessageError.self) { try AirForm.decode(Data()) }
        #expect(throws: MessageError.self) { try AirForm.decode(Data([1])) }

        let entry = try MessageVectorSupport.entry(named: "maria-419")
        let air = try #require(Data(hexString: entry.air[1]["hex"] as! String))
        #expect(throws: MessageError.self) { try AirForm.decode(air.dropLast(2)) }

        let huge = Message(
            from: "a@example.com",
            to: ["b@example.com"],
            date: 1,
            subject: "",
            body: String(repeating: "x", count: AirForm.maxInflatedByteCount + 1)
        )
        let bomb = AirForm.encode(canonicalEncoding: huge.canonicalEncoding, compression: .deflate)
        #expect(bomb.count < AirForm.maxInflatedByteCount)
        let error = #expect(throws: MessageError.self) { try AirForm.decode(bomb) }
        #expect(error?.code == .tooLarge)
    }

    @Test("a message needs v 1 and the right types; empty to is taken (RP-2 §2)")
    func refusesBadMaps() throws {
        let base: [String: Any] = [
            "v": 1, "from": "a@example.com", "to": ["b@example.com"],
            "date": 1, "subject": "", "body": "",
        ]
        _ = try Message(cbor: MessageVectorSupport.cbor(fields: base))
        _ = try Message(cbor: MessageVectorSupport.cbor(fields: [
            "v": 1, "from": "a@example.com", "to": [String](),
            "date": 1, "subject": "", "body": "",
        ]))

        func refused(_ change: (inout [String: Any]) -> Void) {
            var fields = base
            change(&fields)
            #expect(throws: MessageError.self) { try Message(cbor: MessageVectorSupport.cbor(fields: fields)) }
        }
        refused { $0["v"] = 2 }
        refused { $0["date"] = "now" }
        refused { $0["priority"] = "high" }
        refused { $0["reply_to_hex"] = "0102" }
        refused { $0.removeValue(forKey: "body") }
    }

    @Test("a held file too large for the air says so; any other value stays as it came (RP-2 §2)")
    func heldTooLarge() throws {
        let file = Message.HeldFile(name: "a.pdf", type: "application/pdf", size: 9, ref: Data([1]), tooLarge: true)
        var message = Message(from: "a@example.com", to: ["b@example.com"], date: 1, subject: "", body: "", held: [file])
        #expect(try Message(canonicalEncoding: message.canonicalEncoding).held == [file])
        #expect(file != Message.HeldFile(name: "a.pdf", type: "application/pdf", size: 9, ref: Data([1])))

        for odd: CBORValue in [.bool(false), .text("yes")] {
            message.held = [.init(name: "a.pdf", type: "application/pdf", size: 9, ref: Data([1]), unknown: [5: odd])]
            let again = try Message(canonicalEncoding: message.canonicalEncoding)
            #expect(again.held?.first?.tooLarge == false)
            #expect(again.held?.first?.unknown == [5: odd])
            #expect(again.contentID == message.contentID)
        }
    }

    @Test("an address received in capitals stays as it came (RP-0 §6.2)")
    func addressesKeptAsReceived() throws {
        let message = Message(from: "Ana@HamPost.org", to: ["Bo@Example.com"], date: 1, subject: "", body: "")
        let again = try Message(canonicalEncoding: message.canonicalEncoding)
        #expect(again.from == "Ana@HamPost.org")
        #expect(again.to == ["Bo@Example.com"])
    }

    @Test("unknown keys are kept and are part of the content ID (RP-2 §2)")
    func unknownKeys() throws {
        let known = try MessageVectorSupport.message(MessageVectorSupport.entry(named: "maria-419"))
        var extended = known
        extended.unknown[.unsigned(99)] = .text("kept")
        let again = try Message(canonicalEncoding: extended.canonicalEncoding)
        #expect(again.unknown == [.unsigned(99): .text("kept")])
        #expect(again.contentID != known.contentID)
    }
}
