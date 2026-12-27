// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostModem

/// RP-4 §2: JSON Lines, `op`, `id`, and `data` in standard base64 with padding.
@Suite("RP-4 wire")
struct WireTests {
    // MARK: - JSON

    @Test("JSON text reads as RFC 8259 says, an integer apart from a float", arguments: [
        ("null", JSONValue.null),
        (" true ", .bool(true)),
        ("0", .int(0)),
        ("-12", .int(-12)),
        ("1.5", .double(1.5)),
        ("1.0", .double(1)),
        ("1e2", .double(100)),
        ("\"a\\n\\u00e9\\ud83d\\ude00\"", .string("a\né😀")),
        ("[1, [2], {}]", .array([.int(1), .array([.int(2)]), .object([:])])),
    ])
    func readsJSON(_ text: String, _ expected: JSONValue) throws {
        #expect(try JSONValue(parsing: text) == expected)
    }

    @Test("a member named twice is not I-JSON (RP-4 §2)")
    func duplicateMember() {
        #expect(throws: JSONParseError.self) { try JSONValue(parsing: #"{"a": 1, "a": 2}"#) }
    }

    @Test("text that is not JSON is refused", arguments: [
        "", "hello", "{", "[1,]", "{\"a\" 1}", "01", "1.", "-", "\"abc", "\"a\nb\"", "nul", "NaN", "1 2", "{\"a\":1}x",
        "\"\\x\"", "[" + String(repeating: "[", count: 40),
    ])
    func refusesNonJSON(_ text: String) {
        #expect(throws: JSONParseError.self) { try JSONValue(parsing: text) }
    }

    @Test("a value written reads back as it was")
    func roundTrip() throws {
        let value = JSONValue.object([
            "text": .string("quote \" slash \\ tab \t bell \u{07} é 😀"),
            "numbers": .array([.int(-1), .int(Int64.max), .double(0.25)]),
            "flags": .array([.bool(true), .null]),
        ])
        #expect(try JSONValue(parsing: value.serialized()) == value)
    }

    @Test("a message is written with `op`, then `id`, then the rest in name order")
    func writesOpFirst() {
        let message = RPMIMessage(op: "send", id: 7, ["link": .string("c1"), "data": .string("AQ=="), "ref": .string("t1")])
        #expect(RPMIWire.line(of: message) == #"{"op":"send","id":7,"data":"AQ==","link":"c1","ref":"t1"}"#)
    }

    // MARK: - base64

    @Test("`data` is standard base64 with padding: the bytes and the text agree", arguments: [
        (Data(), ""), (Data([0]), "AA=="), (Data([1]), "AQ=="), (Data([0xFB, 0xFF]), "+/8="), (Data([1, 2, 3]), "AQID"),
    ])
    func base64(_ bytes: Data, _ text: String) {
        #expect(RPMIWire.encodeData(bytes) == text)
        #expect(RPMIWire.decodeData(.string(text)) == bytes)
    }

    @Test("base64url, missing padding, stray characters and non-strings are refused", arguments: [
        JSONValue.string("-_8="), .string("AQ"), .string("AQ="), .string("A==="), .string("===="), .string("AQ==AQ=="),
        .string("AQ ="), .string("AQ\n=="), .int(5), .null, .array([]),
    ])
    func refusesOtherBase64(_ value: JSONValue) {
        #expect(RPMIWire.decodeData(value) == nil)
    }

    // MARK: - identifiers and lines

    @Test("an `id` is a string or an integer, and a boolean is neither (RP-4 §2)")
    func identifiers() {
        #expect(RPMIIdentifier(json: .string("s1")) == "s1")
        #expect(RPMIIdentifier(json: .int(4)) == 4)
        #expect(RPMIIdentifier(json: .bool(true)) == nil)
        #expect(RPMIIdentifier(json: .double(1.5)) == nil)
        #expect(RPMIIdentifier(json: .null) == nil)
    }

    @Test("members that RP-4 does not know are ignored (RP-4 §2)")
    func ignoresUnknownMembers() throws {
        guard case .success(let message) = RPMIWire.parse(line: #"{"op":"tune","id":1,"dial_hz":7101000,"colour":[1,{"x":null}]}"#),
              let request = try RPMIRequestMessage(message: message)
        else {
            Issue.record("a good line")
            return
        }
        #expect(request == RPMIRequestMessage(id: 1, request: .tune(dialHz: 7_101_000)))
    }

    @Test("a line is checked in RP-4 §2's order: the line, `hello` first, the `op`, the members")
    func admitsInOrder() throws {
        func admitted(_ line: String, hello: Bool) throws -> String {
            switch RPMIWire.parse(line: line) {
            case .failure(let rejection): return "line: \(rejection.event.message.comparable.serialized())"
            case .success(let message):
                switch RPMIWire.admit(message, helloSaid: hello) {
                case .failure(let rejection): return "admit: \(rejection.event.message.comparable.serialized())"
                case .success(let request): return "ok: \(request.request.op)"
                }
            }
        }
        #expect(try admitted(#"{"op":"status","id":1}"#, hello: false)
            == #"admit: {"code":"refused","id":1,"op":"error"}"#)
        #expect(try admitted(#"{"op":"rig","id":2}"#, hello: true) == #"admit: {"code":"unsupported","id":2,"op":"error"}"#)
        #expect(try admitted(#"{"op":"listen","id":3}"#, hello: true) == #"admit: {"code":"malformed","id":3,"op":"error"}"#)
        #expect(try admitted(#"{"op":"rig","id":2,"data":"-"}"#, hello: false) == #"line: {"code":"malformed","id":2,"op":"error"}"#)
        #expect(try admitted(#"{"op":"status","id":1}"#, hello: true) == "ok: status")
        #expect(try admitted(#"{"op":"hello","id":1,"version":[1,1],"app":"x"}"#, hello: false) == "ok: hello")
    }

    @Test("a `connect` and a `scan` need their `id`; the others do not (RP-4 §4)")
    func needsID() throws {
        func problem(_ text: String) throws -> String? {
            guard case .success(let message) = RPMIWire.parse(line: text) else { return nil }
            do {
                _ = try RPMIRequestMessage(message: message)
                return nil
            } catch {
                return error.text
            }
        }
        #expect(try problem(#"{"op":"connect","remote":"N1CALL-10"}"#) == "no `id`")
        #expect(try problem(#"{"op":"scan","dials":[7101000]}"#) == "no `id`")
        #expect(try problem(#"{"op":"listen","on":true}"#) == nil)
        #expect(try problem(#"{"op":"tone","id":1,"seconds":11}"#) == "`seconds` is not of its type")
        #expect(try problem(#"{"op":"tune","id":1,"dial_hz":0}"#) == "`dial_hz` is not of its type")
    }

    // MARK: - requests and events

    @Test("every request reads back as it was written", arguments: [
        RPMIRequestMessage(id: 1, request: .hello(lowest: 1, highest: 2, app: "RadioPost client 0.1.0")),
        RPMIRequestMessage(id: "c", request: .callsigns(["KK4ODA", "KK4ODA-7"])),
        RPMIRequestMessage(id: 3, request: .listen(false)),
        RPMIRequestMessage(id: 4, request: .connect(remote: "N1CALL-10", as: "KK4ODA", bandwidth: 2300, callSeconds: 14)),
        RPMIRequestMessage(id: 5, request: .connect(remote: "N1CALL-10", as: nil, bandwidth: nil, callSeconds: nil)),
        RPMIRequestMessage(id: nil, request: .send(link: "c1", data: Data([1, 2, 3]), ref: "t1")),
        RPMIRequestMessage(id: nil, request: .send(link: "c1", data: Data(), ref: 7)),
        RPMIRequestMessage(id: 6, request: .disconnect(link: "c1")),
        RPMIRequestMessage(id: 7, request: .abort(link: nil)),
        RPMIRequestMessage(id: 8, request: .abort(link: "c1")),
        RPMIRequestMessage(id: 9, request: .broadcast(data: Data([9]), ref: "b1")),
        RPMIRequestMessage(id: 10, request: .status),
        RPMIRequestMessage(id: 11, request: .dial),
        RPMIRequestMessage(id: 12, request: .tune(dialHz: 3_590_000)),
        RPMIRequestMessage(id: 13, request: .scan(dials: [3_590_000, 7_101_000])),
        RPMIRequestMessage(id: 14, request: .tone(seconds: 10)),
        RPMIRequestMessage(id: 15, request: .connect(
            remote: "N1CALL", as: nil, bandwidth: nil, callSeconds: nil, via: ["N1DIG-4", "N2DIG"]
        )),
        RPMIRequestMessage(id: 16, request: .broadcast(data: Data([9]), ref: nil, dialHz: 10_145_000)),
        RPMIRequestMessage(id: 17, request: .scan(dials: [], stay: true)),
        RPMIRequestMessage(id: 18, request: .stations),
        RPMIRequestMessage(id: 19, request: .beacon(RPMIBeacon())),
        RPMIRequestMessage(id: 20, request: .beacon(RPMIBeacon(
            as: "KK4ODA", ref: "k1", withinSeconds: 600, dialHz: 7_101_000,
            position: RPMIPosition(latitude: 33.78123, longitude: -84.38765, precision: .grid4), modemPosition: false
        ))),
    ])
    func requestsRoundTrip(_ request: RPMIRequestMessage) throws {
        guard case .success(let message) = RPMIWire.parse(line: RPMIWire.line(of: request)) else {
            Issue.record("a line the kit wrote is not read")
            return
        }
        #expect(try RPMIRequestMessage(message: message) == request)
    }

    @Test("every event reads back as it was written", arguments: [
        RPMIEvent.hello(id: 1, version: 1, modem: "Aether HF 0.2.0", caps: RPMICaps(bandwidths: [500, 2300], delivery: true, shared: true, dial: true)),
        .ok(id: 2),
        .error(id: nil, code: .malformed, text: "not JSON"),
        .error(id: "e", code: .claimed, text: nil),
        .incoming(remote: "KK4ODA", local: "N1CALL-10"),
        .connected(id: 3, link: RPMILink(link: "c1", remote: "N1CALL-10", local: "KK4ODA", direction: .outgoing, bandwidth: 2300)),
        .connected(id: nil, link: RPMILink(link: "g1", remote: "KK4ODA", local: "N1CALL-10", direction: .incoming)),
        .arriving(true),
        .failed(id: 3, RPMIFailure(code: .timeout, text: "no answer", heard: true, snrDB: -4.5)),
        .failed(id: 3, RPMIFailure(code: .refused)),
        .received(link: "c1", data: Data([0, 255])),
        .queued(link: "c1", bytes: 201),
        .delivered(link: "c1", ref: "t1"),
        .disconnected(link: "c1", reason: .remote, text: nil),
        .quality(RPMIQuality(link: "c1", snrDB: 12.5, rateBPS: 1200, receiving: true, peerSNRDB: 3)),
        .busy(true),
        .heard(RPMIHeard(callsign: "W1AW", snrDB: -3, bandwidth: 500)),
        .heard(RPMIHeard(callsign: "W1AW", kind: .call, to: "N1CALL", at: 1_795_213_320)),
        .stations(id: 12, [RPMIHeard(
            callsign: "N2CALL", snrDB: 8, bandwidth: 2300, kind: .beacon, answers: true, dialHz: 7_101_000,
            position: RPMIPosition(latitude: 33.5, longitude: -85, precision: .grid4, grid: "EM73"),
            at: 1_795_213_320, form: "rung 0, tone-24", widthHz: 400
        )]),
        .beaconSent(RPMIBeaconSent(ref: "k1", sent: true, dialHz: 7_101_000, form: "rung 0, tone-24", widthHz: 400)),
        .beaconSent(RPMIBeaconSent(sent: false, text: "the channel stayed busy")),
        .dial(id: nil, dialHz: 7_101_000),
        .scan(id: 9, dials: [3_590_000, 7_101_000], scanSeconds: 10, why: nil),
        .scan(id: nil, dials: [], scanSeconds: nil, why: "tuned"),
        .broadcast(RPMIBroadcast(source: "KK4ODA", data: Data([1]))),
        .broadcast(RPMIBroadcast(source: "KK4ODA", data: Data([1]), snrDB: 2, dialHz: 10_145_000)),
        .broadcastSent(ref: "b1", sent: true, text: nil),
        .status(id: 7, RPMIStatus(
            listening: true, callsigns: ["N1CALL-10"], busy: false,
            links: [RPMILinkStatus(link: "a1", remote: "KK4ODA", direction: .incoming, queued: 0)],
            dialHz: 7_082_000, answers: [500, 2300], scanning: [7_082_000, 3_590_000], beaconing: 600
        )),
        .status(id: 8, RPMIStatus(listening: false, callsigns: [], busy: true, links: [])),
    ])
    func eventsRoundTrip(_ event: RPMIEvent) throws {
        guard case .success(let message) = RPMIWire.parse(line: RPMIWire.line(of: event)) else {
            Issue.record("a line the kit wrote is not read")
            return
        }
        #expect(try RPMIEvent(message: message) == event)
    }

    @Test("a host ignores an event it does not know, and members it does not know (RP-4 §2)")
    func hostIgnoresUnknowns() throws {
        #expect(try RPMIEvent(message: RPMIMessage(op: "weather", ["wind": .int(5)])) == .unknown(op: "weather"))
        let message = RPMIMessage(op: "busy", ["busy": .bool(false), "since": .string("noon")])
        #expect(try RPMIEvent(message: message) == .busy(false))
        #expect(throws: RPMIEventProblem.self) { try RPMIEvent(message: RPMIMessage(op: "queued", ["link": .string("c1")])) }
    }

    @Test("caps absent from `hello` read as false (RP-4 §3)")
    func capsDefaults() {
        let caps = RPMICaps(json: .object(["bandwidths": .integers([500]), "max_links": .int(1)]))
        #expect(caps.bandwidths == [500] && !caps.shared && !caps.dial && !caps.scan && !caps.callSeconds && !caps.tone)
        #expect(caps.maxQueue == RPMICaps.defaultMaxQueue)
        #expect(RPMICaps(json: nil) == RPMICaps())
        #expect(caps.via == 0 && !caps.arriving && !caps.heard && !caps.beacon && !caps.position)
        let all = RPMICaps(via: 2, arriving: true, heard: true, beacon: true, position: true)
        #expect(RPMICaps(json: all.json) == all)
        #expect(RPMICaps(json: .object(["via": .int(-1)])).via == 0)
    }

    @Test("a position heard that does not read costs only itself (RP-4 §2, §4.4)")
    func unreadableStations() throws {
        let message = RPMIMessage(op: "stations", id: 1, ["stations": .array([
            .object(["callsign": .string("W1AW"), "position": .object(["lat": .int(91), "lon": .int(0), "precision": .string("exact")])]),
            .object(["kind": .string("beacon")]),
            .int(3),
        ])])
        #expect(try RPMIEvent(message: message) == .stations(id: 1, [RPMIHeard(callsign: "W1AW")]))
    }

    @Test("`hello` versions meet when the host's range holds ours (RP-4 §3)")
    func versions() {
        #expect(RPMIWire.speaks(lowest: 1, highest: 1))
        #expect(RPMIWire.speaks(lowest: 0, highest: 3))
        #expect(!RPMIWire.speaks(lowest: 2, highest: 3))
        #expect(!RPMIWire.speaks(lowest: 3, highest: 1))
    }

    // MARK: - Reading a stream

    @Test("lines are cut at LF, in any pieces")
    func lineBuffer() {
        var buffer = RPMILineBuffer()
        #expect(buffer.push(Data("{\"op\":\"sta".utf8)).isEmpty)
        #expect(buffer.push(Data("tus\"}\n{\"op\":\"dial\"}\n{\"op\"".utf8)) == [.line(#"{"op":"status"}"#), .line(#"{"op":"dial"}"#)])
        #expect(buffer.push(Data(":\"tone\"}\n".utf8)) == [.line(#"{"op":"tone"}"#)])
    }

    @Test("a line that is too long, or not UTF-8, is refused and the reader goes on")
    func lineBufferRefuses() {
        var buffer = RPMILineBuffer(maximumLineBytes: 8)
        #expect(buffer.push(Data("123456789\nok\n".utf8)) == [.refused, .line("ok")])
        #expect(buffer.push(Data("123456789".utf8)) == [.refused])
        #expect(buffer.push(Data("tail\nok\n".utf8)) == [.line("ok")], "the rest of the long line is dropped")
        #expect(buffer.push(Data([0xFF, 0x0A])) == [.refused])
    }
}
