// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
@testable import RadioPostKit
import RadioPostVectors

/// The session engines against the session vectors (vectors/README.md, "Replay"): each engine
/// plays one side, is fed the other side's bytes one at a time, and must write its own side's
/// bytes exactly. The inputs are the vectors' own: the clock, the nonce, the outbox, the cursor,
/// `auto`, and what the user chose to ask for.
@Suite("RP-3 session replays")
struct SessionReplayTests {
    /// `CLIENT_CAPS` of the vectors: compressions 0, 1, 2; PDUs up to 4 096 bytes.
    private static let clientCaps = Caps(compression: [0, 1, 2], maxPDU: 4096)
    /// The client's `auto` in every session vector.
    private static let auto: UInt64 = 1000

    private let world: SessionWorld

    init() throws {
        world = try SessionWorld()
    }

    /// The next transmission an engine has due.
    private func due<Engine: ReplayEngine>(_ engine: inout Engine) throws -> Data {
        let next = engine.nextTransmission()
        return try #require(next, "a transmission due")
    }

    private func session(_ file: String) throws -> [String: Any] {
        try VectorLoader.json(named: file) as! [String: Any]
    }

    /// A client's engine for `session`'s turns, its signatures replayed from the vector.
    private func callerConfig(
        credential: String,
        device: String,
        called: String,
        clock: Int,
        turns: [Turn],
        station: String = "client"
    ) throws -> CallerConfig {
        CallerConfig(
            credential: world.credential(credential),
            signer: try world.replaySigner(device, signatures: signatures(in: turns, from: station)),
            called: called,
            time: UInt64(clock),
            nonce: try nonce(of: turns[0]),
            caps: Self.clientCaps
        )
    }

    // MARK: - session-01

    @Test("session-01, the client's side: five transmissions, byte for byte")
    func session01Client() throws {
        let file = try session("session-01")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        var config = try callerConfig(
            credential: "facundo", device: "device:facundo", called: "N1CALL-10",
            clock: context["client_clock"] as! Int, turns: turns
        )
        config.outbox = [world.outgoing("facundo-reply"), world.outgoing("facundo-to-ana")]
        config.cursor = 418
        config.auto = Self.auto
        config.credentialCached = true
        config.piece = 4096
        // Facundo asks for #420 and leaves the photo, #421, waiting.
        config.chooser = WaitingChoice.serials([420])
        var client = CallerEngine(config: config)

        let events = try replay(&client, turns: turns, as: "client", sendsHello: true)

        #expect(client.isOver && client.transmit() == nil, "hangs up after transmission 5")
        #expect(events.delivered == [world.id("facundo-reply"), world.id("facundo-to-ana")])
        let got = events.received
        #expect(got.map(\.serial) == [419, 420])
        #expect(got.map(\.id) == [world.id("maria-419"), world.id("eoc-420")])
        #expect(events.contains(.welcome(online: true)))
        #expect(events.listed.map(\.serial) == [419, 420, 421])
        #expect(events.last == .end)
    }

    @Test("session-01 with a held attachment asked for: it rides in the REQUEST, and the DONE answers it")
    func heldFilesRideInTheRequest() throws {
        let file = try session("session-01")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        var config = try callerConfig(
            credential: "facundo", device: "device:facundo", called: "N1CALL-10",
            clock: context["client_clock"] as! Int, turns: turns
        )
        config.outbox = [world.outgoing("facundo-reply"), world.outgoing("facundo-to-ana")]
        config.cursor = 418
        config.auto = Self.auto
        config.credentialCached = true
        config.piece = 4096
        config.chooser = WaitingChoice.serials([420])
        config.heldFiles = [HeldFileRequest(serial: 417, ref: Data("held-ref".utf8))]
        var client = CallerEngine(config: config)

        #expect(try client.hello().lowercaseHex == turns[0].bytes.lowercaseHex)
        _ = client.receive(turns[1].bytes)
        let third = try due(&client)
        let request = try #require(Turn(from: "client", bytes: third, receivedCount: third.count).pdus.last)
        #expect(request.type == .request)
        #expect(request[1] == [420])
        #expect(request[2] == [[417, .bytes(Data("held-ref".utf8))]])
        #expect(!client.filesAnswered)
        _ = client.receive(turns[3].bytes)
        #expect(client.filesAnswered)
    }

    // MARK: - session-02

    @Test("session-02: an upload broken and resumed, a download broken and resumed through another gateway")
    func session02BrokenAndResumed() throws {
        let file = try session("session-02")
        let sessions = file["sessions"] as! [[String: Any]]
        let report = world.id("facundo-report")
        let photo = world.id("maria-421")

        func config(_ index: Int, called: String) throws -> CallerConfig {
            let turns = try Turn.turns(of: sessions[index])
            var config = try callerConfig(
                credential: "facundo", device: "device:facundo", called: called,
                clock: sessions[index]["client_clock"] as! Int, turns: turns
            )
            config.nonce = try #require(Data(hexString: sessions[index]["nonce_hex"] as! String))
            config.outbox = [world.outgoing("facundo-report")]
            config.cursor = 420
            config.auto = Self.auto
            config.credentialCached = true
            config.piece = 960
            config.chooser = WaitingChoice.serials([421])
            return config
        }

        // a: the link breaks in his third piece; nothing is delivered, nothing received.
        var a = CallerEngine(config: try config(0, called: "N1CALL-10"))
        var events = try replay(&a, turns: try Turn.turns(of: sessions[0]), as: "client", sendsHello: true)
        #expect(events.delivered.isEmpty)
        #expect(a.linkBroken().held.isEmpty)

        // b: the gateway holds 1 920 bytes; he sends the rest; the photo breaks after 4 800 bytes.
        var b = CallerEngine(config: try config(1, called: "N1CALL-10"))
        events = try replay(&b, turns: try Turn.turns(of: sessions[1]), as: "client", sendsHello: true)
        #expect(events.delivered == [report])
        let held = b.linkBroken().held
        #expect(held.count == 1)
        #expect(held[0].id == photo)
        #expect(held[0].held.count == 4800)
        #expect(held[0].serial == 421)

        // c: through another gateway, a first visit: the rest of the photo, from the bytes held.
        var cConfig = try config(2, called: "N2CALL-5")
        cConfig.outbox = []
        cConfig.partials = held
        cConfig.credentialCached = false
        cConfig.chooser = WaitingChoice.nothing
        var c = CallerEngine(config: cConfig)
        events = try replay(&c, turns: try Turn.turns(of: sessions[2]), as: "client", sendsHello: true)
        #expect(c.isOver)
        #expect(events.received.map(\.serial) == [421])
        #expect(events.received.map(\.id) == [photo])
    }

    // MARK: - session-03

    /// Facundo calling Ana's station. When the call differs from the vector's, its signatures
    /// are CryptoKit's own (`replayed` false).
    private func stationCaller(
        _ file: [String: Any],
        called: String = "N0CALL",
        replayed: Bool = true
    ) throws -> CallerEngine {
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        var config = try callerConfig(
            credential: "facundo", device: "device:facundo", called: called,
            clock: context["caller_clock"] as! Int, turns: turns, station: "caller"
        )
        if !replayed {
            config.signer = try world.signer("device:facundo")
        }
        config.outbox = [world.outgoing("facundo-direct"), world.outgoing("facundo-to-eoc")]
        config.auto = Self.auto
        config.piece = 4096
        config.station = world.trust
        return CallerEngine(config: config)
    }

    private func stationCalled(_ file: [String: Any], trust: StationTrust? = nil) throws -> CalledEngine {
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        let note = world.outgoing("ana-to-facundo")
        let config = CalledConfig(
            credential: world.credential("ana"),
            signer: try world.replaySigner("device:ana", signatures: signatures(in: turns, from: "called")),
            time: UInt64(context["called_clock"] as! Int),
            sessionID: try #require(Data(hexString: context["session_id_hex"] as! String)),
            challenge: Data(repeating: 7, count: 16),
            trust: trust ?? world.trust,
            caps: Self.clientCaps,
            piece: 4096,
            mailFor: { address in
                guard address == "facundo@radiopost.org" else { return [] }
                return [(serial: UInt64(1), message: note)]
            }
        )
        return CalledEngine(config: config)
    }

    @Test("session-03, the caller: Facundo calls Ana's station")
    func session03Caller() throws {
        let file = try session("session-03")
        var caller = try stationCaller(file)
        let events = try replay(&caller, turns: try Turn.turns(of: file), as: "caller", sendsHello: true)
        #expect(caller.isOver && caller.transmit() == nil, "hangs up after transmission 4")
        #expect(events.contains { if case .stationProved(let body) = $0 { body.address == "ana@hampost.org" } else { false } })
        #expect(events.delivered == [world.id("facundo-direct")])
        #expect(events.received.map(\.serial) == [1])
        #expect(events.received.map(\.id) == [world.id("ana-to-facundo")])
    }

    @Test("session-03, the station called: it takes one message, refuses the other, and proves itself")
    func session03Called() throws {
        let file = try session("session-03")
        let turns = try Turn.turns(of: file)
        var station = try stationCalled(file)
        let events = try replay(&station, turns: turns, as: "called", sendsHello: false)
        #expect(station.transmit() == nil)
        #expect(station.callerBody?.address == "facundo@radiopost.org")
        let nonce = try nonce(of: turns[0])
        #expect(station.seen?.address == "facundo@radiopost.org")
        #expect(station.seen?.nonce == nonce, "the replay cache's new entry")
        #expect(events.received.map(\.id) == [world.id("facundo-direct")])
        #expect(events.received.map(\.serial) == [nil])
        #expect(events.delivered == [world.id("ana-to-facundo")])
    }

    @Test("session-03 proofs: each engine holds what its station reports (direct.json)")
    func session03Proofs() throws {
        let file = try session("session-03")
        let direct = try VectorLoader.json(named: "direct") as! [String: Any]
        var caller = try stationCaller(file)
        var station = try stationCalled(file)
        #expect(caller.proofs == nil)
        _ = try runToEnd(&caller, &station)
        for (name, proofs) in [
            ("as Facundo reports it", try #require(caller.proofs)),
            ("Ana's own report, sent to radiopost.org", try #require(station.proofs)),
        ] {
            let cases = direct["cases"] as! [[String: Any]]
            let report = try #require(cases.first { $0["what"] as? String == name })["session"] as! [String: Any]
            #expect(UInt64(report["started"] as! Int) == proofs.started, Comment(rawValue: name))
            #expect(proofs.mine == proof(report["mine"] as! [String: Any]), Comment(rawValue: name))
            #expect(proofs.theirs == proof(report["theirs"] as! [String: Any]), Comment(rawValue: name))
        }
    }

    private func proof(_ report: [String: Any]) -> SessionProof {
        func decode(_ key: String) -> Data { JWS.base64URLDecode(report[key] as! String)! }
        return SessionProof(
            statement: decode("statement"), signature: decode("signature"), credential: decode("credential")
        )
    }

    /// Joins a caller and a called engine with no vector between them; returns what each wrote.
    private func runToEnd(_ caller: inout CallerEngine, _ station: inout CalledEngine) throws -> [Data] {
        var written = [try caller.hello()]
        for _ in 0..<8 {
            let last = written[written.count - 1]
            let next: Data?
            if written.count.isMultiple(of: 2) {
                _ = caller.receive(last)
                next = caller.transmit()
            } else {
                _ = station.receive(last)
                next = station.transmit()
            }
            guard let next else { break }
            written.append(next)
        }
        return written
    }

    @Test("session-03, engine to engine: the same transmissions come out with no vector between them")
    func session03EngineToEngine() throws {
        let file = try session("session-03")
        var caller = try stationCaller(file)
        var station = try stationCalled(file)
        let written = try runToEnd(&caller, &station)
        #expect(written.map(\.lowercaseHex) == (try Turn.turns(of: file)).map(\.bytes.lowercaseHex))
        #expect(caller.isOver)
    }

    @Test("a station called at an SSID of its callsign answers (RP-1 §6.3 step 3)")
    func stationAnswersAtAnSSID() throws {
        let file = try session("session-03")
        var caller = try stationCaller(file, called: "N0CALL-2", replayed: false)
        var station = try stationCalled(file)
        _ = try runToEnd(&caller, &station)
        #expect(caller.isOver)
        #expect(caller.proofs != nil)
        #expect(station.proofs != nil)
    }

    @Test("a station that trusts no post office refuses the caller with ERROR")
    func stationRefusesAnUnknownPostOffice() throws {
        let file = try session("session-03")
        let turns = try Turn.turns(of: file)
        var lonely = try stationCalled(file, trust: StationTrust(postOffices: PostOfficeKeyStore()))
        let events = lonely.receive(turns[0].bytes)
        #expect(events.contains(.refused(.unknownPostOffice)))
        let answer = try due(&lonely)
        let pdu = try Framing.unframe(answer)
        #expect(pdu.type == .error)
        #expect(pdu[1]?.uint == ErrorCode.unknownPostOffice.rawValue)
        #expect(lonely.isOver)
    }

    @Test("mail for another account that reaches the station called is refused and dropped (RP-3 §10)")
    func stationRefusesMailForAnotherAccount() throws {
        let file = try session("session-03")
        let turns = try Turn.turns(of: file)
        var station = try stationCalled(file)
        _ = station.receive(turns[0].bytes)
        _ = try due(&station)
        let eoc = world.outgoing("facundo-to-eoc")
        let bytes = try Framing.frame(.msg(id: eoc.id, offset: 0, total: UInt64(eoc.air.count), data: eoc.air))
            + Framing.frame(.done)
        let events = station.receive(bytes)
        #expect(events.contains(.failed(id: eoc.id, code: .refusedByPolicy)))
        let receipt = try Framing.unframe(try due(&station))
        #expect(receipt.type == .receipt)
        #expect(receipt[3]?.arrayValue?.count == 1)
    }

    @Test("a station that cannot prove itself gets ERROR, and nothing is taken from it")
    func callerRefusesABadProof() throws {
        let file = try session("session-03")
        let turns = try Turn.turns(of: file)
        var caller = try stationCaller(file)
        _ = try caller.hello()
        // Ana's signature, one bit changed.
        let pdus = turns[1].pdus.map { pdu -> PDU in
            guard pdu.type == .welcome, var signature = pdu[15]?.dataValue else { return pdu }
            signature[signature.startIndex] ^= 1
            return pdu.setting(15, to: .bytes(signature))
        }
        var altered = Data()
        for pdu in pdus { altered.append(try Framing.frame(pdu)) }
        let events = caller.receive(altered)
        #expect(events.contains(.end))
        #expect(!events.contains { if case .received = $0 { true } else if case .stationProved = $0 { true } else { false } })
        let error = try Framing.unframe(try due(&caller))
        #expect(error[1]?.uint == ErrorCode.signatureInvalid.rawValue)
    }

    @Test("a call for station-to-station mail that a gateway answers is ended, and the client says why")
    func gatewayAnswersAStationCall() throws {
        let file = try session("session-01")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        var config = try callerConfig(
            credential: "facundo", device: "device:facundo", called: "N1CALL-10",
            clock: context["client_clock"] as! Int, turns: turns
        )
        config.outbox = [world.outgoing("facundo-reply")]
        config.auto = Self.auto
        config.credentialCached = true
        config.station = world.trust
        config.signer = try world.signer("device:facundo")
        var client = CallerEngine(config: config)
        _ = try client.hello()
        let events = client.receive(turns[1].bytes)
        #expect(events == [.notAStation, .refused(.notAuthorized), .end], "nothing taken, nothing sent")
        let error = try Framing.unframe(try due(&client))
        #expect(error.type == .error)
        #expect(error[1]?.uint == ErrorCode.notAuthorized.rawValue)
        #expect(error[2]?.stringValue == CallerEngine.notAStationText)
    }

    // MARK: - Challenge, credential, renewal

    @Test("an unsigned HELLO is answered with a challenge, and AUTH with the station's proof")
    func challengeFlow() throws {
        let file = try session("session-03")
        var caller = try stationCaller(file)
        var station = try stationCalled(file)
        // Real signatures: CryptoKit's need not equal the vector's.
        var callerConfig = try CallerConfig(
            credential: world.credential("facundo"), signer: world.signer("device:facundo"),
            called: "N0CALL", time: UInt64((file["context"] as! [String: Any])["caller_clock"] as! Int), nonce: Data(repeating: 9, count: 8),
            outbox: [world.outgoing("facundo-direct")], auto: Self.auto, caps: Self.clientCaps,
            signsHello: false, piece: 4096, station: world.trust
        )
        callerConfig.credentialCached = false
        caller = CallerEngine(config: callerConfig)
        let context = file["context"] as! [String: Any]
        station = CalledEngine(config: CalledConfig(
            credential: world.credential("ana"), signer: try world.signer("device:ana"),
            time: UInt64(context["called_clock"] as! Int), sessionID: Data(repeating: 1, count: 8),
            challenge: Data(repeating: 7, count: 16), trust: world.trust, caps: Self.clientCaps, piece: 4096,
            mailFor: { _ in [] }
        ))
        let hello = try caller.hello()
        _ = station.receive(hello)
        let challenge = try Framing.unframe(try due(&station))
        #expect(challenge.type == .welcome)
        #expect(challenge[3]?.uint == 1, "status sign")
        #expect(challenge[4]?.dataValue == Data(repeating: 7, count: 16))
        #expect(challenge[7] == nil && challenge[5] == nil, "no accept, decline or waiting")

        _ = caller.receive(try Framing.frame(challenge))
        let auth = try due(&caller)
        #expect(try Framing.unframe(auth).type == .auth)
        let events = station.receive(auth)
        #expect(events.contains { if case .stationProved = $0 { true } else { false } })
        #expect(station.seen == nil, "challenge form: no nonce enters the replay cache")
        let transmission = try due(&station)
        let welcome = try #require(Turn(from: "called", bytes: transmission, receivedCount: transmission.count).pdus.first)
        #expect(welcome[3]?.uint == 0, "ready")
    }

    @Test("a challenge signed is the caller's proof, with its HELLO nonce (RP-1 §6.4, RP-5 §6.6)")
    func challengeSignedIsTheCallersProof() throws {
        let file = try session("session-03")
        let context = file["context"] as! [String: Any]
        let note = world.outgoing("ana-to-facundo")
        let nonce = Data(repeating: 9, count: 8)
        var caller = CallerEngine(config: CallerConfig(
            credential: world.credential("facundo"), signer: try world.signer("device:facundo"),
            called: "N0CALL",
            time: UInt64(context["caller_clock"] as! Int) &+ 3_600,
            nonce: nonce,
            outbox: [world.outgoing("facundo-direct")], auto: Self.auto, caps: Self.clientCaps,
            piece: 4096, station: world.trust
        ))
        var station = CalledEngine(config: CalledConfig(
            credential: world.credential("ana"), signer: try world.signer("device:ana"),
            time: UInt64(context["called_clock"] as! Int), sessionID: Data(repeating: 1, count: 8),
            challenge: Data(repeating: 7, count: 16), trust: world.trust, caps: Self.clientCaps, piece: 4096,
            mailFor: { address in
                guard address == "facundo@radiopost.org" else { return [] }
                return [(serial: 1, message: note)]
            }
        ))
        _ = try runToEnd(&caller, &station)
        #expect(caller.isOver)
        let his = try #require(caller.proofs)
        let hers = try #require(station.proofs)
        let statement = try SessionStatement.decode(his.mine.statement)
        #expect(statement.challenge == Data(repeating: 7, count: 16))
        #expect(his.nonce == nonce)
        #expect(hers.nonce == nonce)
        #expect(his.mine == hers.theirs)
        #expect(his.theirs == hers.mine)
    }

    @Test("a partial offset at or past the air form's end is taken as 0 (RP-3 §7)")
    func partialOffsetPastTheEndIsTakenAsZero() throws {
        let file = try session("session-03")
        let context = file["context"] as! [String: Any]
        let note = world.outgoing("ana-to-facundo")
        var held = note.air
        held.append(0)
        var caller = CallerEngine(config: CallerConfig(
            credential: world.credential("facundo"), signer: try world.signer("device:facundo"),
            called: "N0CALL", time: UInt64(context["caller_clock"] as! Int),
            nonce: Data(repeating: 9, count: 8),
            outbox: [world.outgoing("facundo-direct")], auto: Self.auto,
            partials: [Partial(id: note.id, held: held, total: UInt64(note.air.count), serial: 1)],
            caps: Self.clientCaps, piece: 4096, station: world.trust
        ))
        var station = try stationCalledLive(file)
        let events = try runToEndEvents(&caller, &station)
        #expect(events.caller.received.contains { $0.serial == 1 && $0.id == note.id })
    }

    @Test("an address in capitals is the same account (RP-0 §6.2, RP-3 §10)")
    func anAddressInCapitalsIsTheSameAccount() throws {
        let file = try session("session-03")
        let context = file["context"] as! [String: Any]
        var message = world.outgoing("facundo-direct").message
        message.to = ["Ana@HamPost.org"]
        let shouted = OutgoingMessage(message: message, compression: .none)
        var caller = CallerEngine(config: CallerConfig(
            credential: world.credential("facundo"), signer: try world.signer("device:facundo"),
            called: "N0CALL", time: UInt64(context["caller_clock"] as! Int),
            nonce: Data(repeating: 9, count: 8),
            outbox: [shouted], auto: Self.auto, caps: Self.clientCaps,
            piece: 4096, station: world.trust
        ))
        var station = try stationCalledLive(file)
        let events = try runToEndEvents(&caller, &station)
        #expect(events.called.received.contains { $0.id == shouted.id })
        #expect(events.caller.delivered.contains(shouted.id))
    }

    /// Ana's station with live signatures (not the vector's), for sessions that diverge from session-03.
    private func stationCalledLive(_ file: [String: Any]) throws -> CalledEngine {
        let context = file["context"] as! [String: Any]
        let note = world.outgoing("ana-to-facundo")
        return CalledEngine(config: CalledConfig(
            credential: world.credential("ana"),
            signer: try world.signer("device:ana"),
            time: UInt64(context["called_clock"] as! Int),
            sessionID: Data(repeating: 1, count: 8),
            challenge: Data(repeating: 7, count: 16),
            trust: world.trust,
            caps: Self.clientCaps,
            piece: 4096,
            mailFor: { address in
                guard address == "facundo@radiopost.org" else { return [] }
                return [(serial: 1, message: note)]
            }
        ))
    }

    /// Like `runToEnd`, but keeps each side's session events.
    private func runToEndEvents(
        _ caller: inout CallerEngine,
        _ station: inout CalledEngine
    ) throws -> (caller: [SessionEvent], called: [SessionEvent]) {
        var callerEvents: [SessionEvent] = []
        var calledEvents: [SessionEvent] = []
        var written = [try caller.hello()]
        for _ in 0..<16 {
            let last = written[written.count - 1]
            let next: Data?
            if written.count.isMultiple(of: 2) {
                callerEvents.append(contentsOf: caller.receive(last))
                next = caller.transmit()
            } else {
                calledEvents.append(contentsOf: station.receive(last))
                next = station.transmit()
            }
            guard let next else { break }
            written.append(next)
        }
        return (callerEvents, calledEvents)
    }

    @Test("a caller that sent only a credential hash sends the credential when asked")
    func credentialWhenAsked() throws {
        let file = try session("session-03")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        let config = CallerConfig(
            credential: world.credential("facundo"), signer: try world.signer("device:facundo"),
            called: "N0CALL", time: UInt64(context["caller_clock"] as! Int),
            nonce: try nonce(of: turns[0]), caps: Self.clientCaps, credentialCached: true
        )
        var caller = CallerEngine(config: config)
        var station = try stationCalled(file)
        let hello = try Framing.unframe(try caller.hello())
        #expect(hello[13] == nil && hello[14]?.dataValue == world.credential("facundo").hash)
        _ = station.receive(try Framing.frame(hello))
        let ask = try Framing.unframe(try due(&station))
        #expect(ask[3]?.uint == 2, "status credential")
        _ = caller.receive(try Framing.frame(ask))
        let answer = try Framing.unframe(try due(&caller))
        #expect(answer.type == .credential)
        #expect(answer[1]?.dataValue == world.credential("facundo").bytes)
        let events = station.receive(try Framing.frame(answer))
        #expect(events.contains { if case .stationProved = $0 { true } else { false } })
    }

    @Test("a renewed credential from the gateway is handed to the program (RP-3 §5.8)")
    func renewedCredential() throws {
        let file = try session("session-01")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        var config = try callerConfig(
            credential: "facundo", device: "device:facundo", called: "N1CALL-10",
            clock: context["client_clock"] as! Int, turns: turns
        )
        config.caps.renew = true
        config.signer = try world.signer("device:facundo")
        var client = CallerEngine(config: config)
        let hello = try Framing.unframe(try client.hello())
        #expect(hello[12]?[3] == true)
        let renewed = Data("renewed".utf8)
        let events = client.receive(turns[1].bytes + (try Framing.frame(.credential(renewed))))
        #expect(events.contains(.newCredential(renewed)))
    }

    @Test("a PDU out of turn, an unknown type, and a frame over max_pdu end the session with ERROR")
    func caller_refusesWhatItShouldNotTake() throws {
        let file = try session("session-01")
        let turns = try Turn.turns(of: file)
        let context = file["context"] as! [String: Any]
        func fresh() throws -> CallerEngine {
            var config = try callerConfig(
                credential: "facundo", device: "device:facundo", called: "N1CALL-10",
                clock: context["client_clock"] as! Int, turns: turns
            )
            config.signer = try world.signer("device:facundo")
            var client = CallerEngine(config: config)
            _ = try client.hello()
            return client
        }
        var early = try fresh()
        #expect(early.receive(try Framing.frame(.done)).contains(.refused(.malformed)) == false, "DONE is taken in any state")
        var msg = try fresh()
        let piece = PDU.msg(id: world.id("maria-419"), offset: 0, total: 1, data: Data([0]))
        #expect(msg.receive(try Framing.frame(piece)).contains(.refused(.malformed)), "MSG before WELCOME")
        var unknown = try fresh()
        #expect(unknown.receive(Data([0x00, 0x04, 0xA1, 0x00, 0x18, 0x63])).contains(.refused(.malformed)))
        var large = try fresh()
        #expect(large.receive(Data([0x10, 0x01])).contains(.refused(.tooLarge)), "length 4 097 over max_pdu 4 096")
        let error = try Framing.unframe(try due(&large))
        #expect(error[1]?.uint == ErrorCode.tooLarge.rawValue)
    }

    // MARK: - session-05 and queued.json

    @Test("session-05, local delivery: Shelter 3 hands over a message; Facundo asks for it by content ID")
    func session05LocalDelivery() throws {
        let file = try session("session-05")
        let sessions = file["sessions"] as! [[String: Any]]

        // a: Ana's copy, #501, comes unasked; the message for Facundo goes up.
        let first = try Turn.turns(of: sessions[0])
        var shelterConfig = try callerConfig(
            credential: "shelter3-n3call", device: "device:shelter3-n3call", called: "N2CALL-5",
            clock: sessions[0]["client_clock"] as! Int, turns: first
        )
        shelterConfig.outbox = [world.outgoing("shelter3-to-facundo")]
        shelterConfig.auto = Self.auto
        shelterConfig.credentialCached = true
        shelterConfig.piece = 960
        var shelter = CallerEngine(config: shelterConfig)
        var events = try replay(&shelter, turns: first, as: "client", sendsHello: true)
        #expect(shelter.isOver)
        #expect(events.received.map(\.serial) == [501])
        #expect(events.received.map(\.id) == [world.id("ana-to-shelter3")])
        #expect(events.delivered == [world.id("shelter3-to-facundo")])
        #expect(events.contains(.welcome(online: false)))
        #expect(events.contains { if case .notice = $0 { true } else { false } }, "No Internet here")

        // b: listing only; the message is local: serial 0, flag 4, asked for by content ID.
        let second = try Turn.turns(of: sessions[1])
        var facundoConfig = try callerConfig(
            credential: "facundo", device: "device:facundo", called: "N2CALL-5",
            clock: sessions[1]["client_clock"] as! Int, turns: second
        )
        facundoConfig.cursor = 421
        facundoConfig.auto = 0
        facundoConfig.credentialCached = true
        facundoConfig.piece = 960
        facundoConfig.chooser = WaitingChoice.everything
        var facundo = CallerEngine(config: facundoConfig)
        events = try replay(&facundo, turns: second, as: "client", sendsHello: true)
        #expect(facundo.isOver)
        #expect(events.listed.map(\.serial) == [0])
        #expect(events.listed.map(\.flags) == [.local])
        #expect(events.received.map(\.serial) == [nil], "taken without a serial")
        #expect(events.received.map(\.id) == [world.id("shelter3-to-facundo")])
    }

    @Test("queued.json: offered again to an online gateway, declined already-have, and the client shows it sent")
    func queuedOfferedAgain() throws {
        let file = try session("queued")
        let queued = file["session"] as! [String: Any]
        let turns = try Turn.turns(of: queued)
        var config = try callerConfig(
            credential: "shelter3-n3call", device: "device:shelter3-n3call", called: "N1CALL-10",
            clock: queued["client_clock"] as! Int, turns: turns
        )
        config.outbox = [world.outgoing("shelter3-to-facundo")]
        config.auto = Self.auto
        config.credentialCached = false
        config.piece = 960
        var client = CallerEngine(config: config)
        let events = try replay(&client, turns: turns, as: "client", sendsHello: true)
        #expect(client.isOver)
        #expect(events.contains(.notTaken(id: world.id("shelter3-to-facundo"), code: .alreadyHave)))
        #expect(events.contains(.welcome(online: true)), "an online gateway's receipt is a delivery")
        #expect(events.delivered.isEmpty)
    }

    @Test("queued.json offer cases: when a client offers a queued message again (RP-7 §3.6)")
    func queuedOfferCases() throws {
        let file = try session("queued")
        for entry in file["offer_cases"] as! [[String: Any]] {
            let cutOff = (entry["cut_off_when_last_called"] as! [String: Bool])
            let offers = QueuedMail.shouldOffer(
                queuedAt: UInt64(entry["queued_at"] as! Int), calling: entry["calling"] as! String,
                cutOffWhenLastCalled: cutOff, now: UInt64(entry["now"] as! Int)
            )
            #expect(offers == (entry["expect"] as! Bool), Comment(rawValue: entry["what"] as! String))
        }
    }

    @Test("queued.json view cases: how the client shows a queued message (RP-7 §3.6)")
    func queuedViewCases() throws {
        let file = try session("queued")
        let names: [String: QueuedMail.View] = [
            "queued": .queued, "sent": .sent, "may have been dropped": .mayHaveBeenDropped,
        ]
        for entry in file["view_cases"] as! [[String: Any]] {
            let view = QueuedMail.view(
                queuedAt: UInt64(entry["queued_at"] as! Int), confirmed: entry["confirmed"] as! Bool,
                now: UInt64(entry["now"] as! Int)
            )
            #expect(view == names[entry["expect"] as! String], Comment(rawValue: entry["what"] as! String))
        }
    }
}
