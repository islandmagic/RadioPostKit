// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostModem

/// Reads an adapter's events one at a time. One test task reads it, so sharing it is safe.
private final class EventReader: @unchecked Sendable {
    private var iterator: AsyncStream<RPMIEvent>.Iterator

    init(_ events: AsyncStream<RPMIEvent>) {
        iterator = events.makeAsyncIterator()
    }

    func next() async -> RPMIEvent? {
        await iterator.next()
    }

    /// The next event that `matches`, skipping those that do not (a `queued` on the way).
    func next(where matches: (RPMIEvent) -> Bool) async -> RPMIEvent? {
        while let event = await next() {
            if matches(event) { return event }
        }
        return nil
    }
}

/// A TCP adapter and what a host does with it, for the tests.
private final class Station: @unchecked Sendable {
    let adapter: TCPModemAdapter
    let events: EventReader
    private var lastID: Int64 = 0

    init(_ configuration: TCPModemConfiguration) {
        adapter = TCPModemAdapter(configuration: configuration)
        events = EventReader(adapter.events)
    }

    /// Sends the request with the next `id` (a `send` has none, RP-4 §5), and returns that `id`.
    @discardableResult
    func tell(_ request: RPMIRequest) async throws -> RPMIIdentifier {
        lastID += 1
        let id = RPMIIdentifier.integer(lastID)
        let takesID: Bool
        if case .send = request { takesID = false } else { takesID = true }
        try await adapter.submit(RPMIRequestMessage(id: takesID ? id : nil, request: request))
        return id
    }

    /// Sends the request and returns the next event: its answer.
    func ask(_ request: RPMIRequest) async throws -> RPMIEvent? {
        try await tell(request)
        return await events.next()
    }

    func answersOK(_ request: RPMIRequest) async throws -> Bool {
        let id = try await tell(request)
        return await events.next() == .ok(id: id)
    }

    /// Says hello, takes the callsigns and listens.
    func listen(as callsigns: [String]) async throws {
        _ = try await ask(.hello(lowest: 1, highest: 1, app: "test"))
        #expect(try await answersOK(.callsigns(callsigns)))
        #expect(try await answersOK(.listen(true)))
    }

    func hello(as callsigns: [String]) async throws {
        _ = try await ask(.hello(lowest: 1, highest: 1, app: "test"))
        #expect(try await answersOK(.callsigns(callsigns)))
    }

    /// The link of the next `connected`.
    func nextLink() async -> RPMILink? {
        guard case .connected(_, let link)? = await events.next(where: {
            if case .connected = $0 { true } else { false }
        }) else { return nil }
        return link
    }
}

/// RP-4 §9.5: two TCP adapters, one calling the other over a network in one process.
@Suite("RP-4 TCP adapter")
struct TCPModemAdapterTests {
    private static let host = "gw.test"
    private static let quickTimeout = Duration.milliseconds(200)

    private func configuration(
        _ network: InMemoryNetwork, port: UInt16 = 0, timeout: Duration = .seconds(30)
    ) -> TCPModemConfiguration {
        TCPModemConfiguration(network: network, port: port, openingTimeout: timeout)
    }

    /// A gateway that listens as N1CALL-10, and the remote that calls it.
    private func gateway(_ network: InMemoryNetwork, callsigns: [String] = ["N1CALL-10"]) async throws -> (Station, String) {
        let gateway = Station(configuration(network))
        try await gateway.listen(as: callsigns)
        let port = try #require(await gateway.adapter.listeningPort)
        return (gateway, "\(callsigns[0])@\(Self.host):\(port)")
    }

    private func client(_ network: InMemoryNetwork, as callsign: String = "KK4ODA") async throws -> Station {
        let client = Station(configuration(network))
        try await client.hello(as: [callsign])
        return client
    }

    // MARK: - Hello

    @Test("hello says what a TCP link is: one link, no delivery, no radio (RP-4 §3, §9.5)", .timeLimit(.minutes(1)))
    func hello() async throws {
        let station = Station(configuration(InMemoryNetwork()))
        let answer = try await station.ask(.hello(lowest: 1, highest: 1, app: "test"))
        guard case .hello(_, let version, _, let caps)? = answer else {
            Issue.record("hello answered with \(String(describing: answer))")
            return
        }
        #expect(version == 1)
        #expect(caps.maxLinks == 1)
        #expect(caps.delivery == false)
        #expect(caps.broadcast == false)
        #expect(caps.regulatory == false)
        #expect(caps.shared == false)
        #expect(caps.bandwidths.isEmpty)
    }

    @Test("a request before hello is refused; an op a TCP link lacks is unsupported (RP-4 §7)", .timeLimit(.minutes(1)))
    func refusals() async throws {
        let station = Station(configuration(InMemoryNetwork()))
        let early = try await station.ask(.status)
        guard case .error(_, let code, _)? = early else {
            Issue.record("not refused: \(String(describing: early))")
            return
        }
        #expect(code == .refused)
        _ = try await station.ask(.hello(lowest: 1, highest: 1, app: "test"))
        for request in [RPMIRequest.broadcast(data: Data([1]), ref: nil), .dial, .tune(dialHz: 7_100_000), .scan(dials: [7_100_000]), .tone(seconds: 1), .stations, .beacon(RPMIBeacon())] {
            guard case .error(_, let code, _)? = try await station.ask(request) else {
            Issue.record("\(request) allowed")
            return
        }
            #expect(code == .unsupported)
        }
        let wrong: [RPMIRequest] = [
            .beacon(RPMIBeacon(withinSeconds: 0)), .tune(dialHz: 0), .tone(seconds: 11),
            .broadcast(data: Data([1]), ref: nil, dialHz: 0),
        ]
        for request in wrong {
            guard case .error(_, let code, _)? = try await station.ask(request) else {
                Issue.record("\(request) allowed")
                return
            }
            #expect(code == .malformed, "checked before `unsupported` (RP-4 §2)")
        }
        guard case .error(_, let notListening, _)? = try await station.ask(.listen(true)) else {
            Issue.record("listen without callsigns")
            return
        }
        #expect(notListening == .refused)
    }

    @Test("a host that speaks only another version is turned away, and the adapter closes its stream (RP-4 §3)", .timeLimit(.minutes(1)))
    func version() async throws {
        let station = Station(configuration(InMemoryNetwork()))
        guard case .error(_, let code, _)? = try await station.ask(.hello(lowest: 2, highest: 3, app: "test")) else {
            Issue.record("version 2 accepted")
            return
        }
        #expect(code == .unsupportedVersion)
        #expect(await station.events.next() == nil)
    }

    // MARK: - Calls

    @Test("a call is answered OK, then the hosts' bytes pass both ways, as they are (RP-4 §9.5)", .timeLimit(.minutes(1)))
    func bytePipe() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        let id = try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        #expect(await client.events.next() == .ok(id: id))
        let up = try #require(await client.nextLink())
        #expect(up.remote == "N1CALL-10")
        #expect(up.local == "KK4ODA")
        #expect(up.direction == .outgoing)
        #expect(await gateway.events.next() == .incoming(remote: "KK4ODA", local: "N1CALL-10"))
        let answered = try #require(await gateway.nextLink())
        #expect(answered.remote == "KK4ODA")
        #expect(answered.local == "N1CALL-10")
        #expect(answered.direction == .incoming)

        let request = Data((0...255).map(UInt8.init))
        try await client.tell(.send(link: up.link, data: request, ref: nil))
        #expect(await gateway.events.next(where: { event in
            if case .received(_, let data) = event { data == request } else { false }
        }) != nil)
        try await gateway.tell(.send(link: answered.link, data: Data("pong".utf8), ref: nil))
        #expect(await client.events.next(where: { event in
            if case .received(let link, let data) = event { link == up.link && data == Data("pong".utf8) } else { false }
        }) != nil)
    }

    @Test("queued tells the bytes still waiting, and ends at 0 once they are written (RP-4 §5)", .timeLimit(.minutes(1)))
    func queued() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        let up = try #require(await client.nextLink())
        _ = try #require(await gateway.nextLink())
        try await client.tell(.send(link: up.link, data: Data(repeating: 7, count: 5), ref: nil))
        #expect(await client.events.next(where: { if case .queued = $0 { true } else { false } }) == .queued(link: up.link, bytes: 5))
        #expect(await client.events.next(where: { if case .queued = $0 { true } else { false } }) == .queued(link: up.link, bytes: 0))
    }

    @Test("disconnect is `local` for the host that asked, `remote` for the other; status shows the link", .timeLimit(.minutes(1)))
    func disconnect() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        let up = try #require(await client.nextLink())
        _ = try #require(await gateway.nextLink())
        guard case .status(_, let status)? = try await client.ask(.status) else {
            Issue.record("no status")
            return
        }
        #expect(status.callsigns == ["KK4ODA"])
        #expect(status.links == [RPMILinkStatus(link: up.link, remote: "N1CALL-10", direction: .outgoing, queued: 0)])

        try await client.tell(.send(link: up.link, data: Data("last words".utf8), ref: nil))
        let id = try await client.tell(.disconnect(link: up.link))
        #expect(await client.events.next(where: { if case .ok = $0 { true } else { false } }) == .ok(id: id))
        #expect(await client.events.next(where: { if case .disconnected = $0 { true } else { false } })
                == .disconnected(link: up.link, reason: .local, text: nil))
        // What was queued went first, and the gateway sees the link end after it.
        #expect(await gateway.events.next(where: { event in
            if case .received(_, let data) = event { data == Data("last words".utf8) } else { false }
        }) != nil)
        guard case .disconnected(_, let reason, _)? = await gateway.events.next(where: { if case .disconnected = $0 { true } else { false } }) else {
            Issue.record("the gateway was not told")
            return
        }
        #expect(reason == .remote)
    }

    @Test("abort ends a link now; the other side sees `remote`", .timeLimit(.minutes(1)))
    func abortLink() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        let up = try #require(await client.nextLink())
        let answered = try #require(await gateway.nextLink())
        #expect(try await client.answersOK(.abort(link: up.link)))
        #expect(await client.events.next() == .disconnected(link: up.link, reason: .local, text: nil))
        #expect(await gateway.events.next() == .disconnected(link: answered.link, reason: .remote, text: nil))
        // The link is gone.
        guard case .error(_, let code, _)? = try await client.ask(.disconnect(link: up.link)) else {
            Issue.record("a link that ended")
            return
        }
        #expect(code == .notConnected)
    }

    @Test("a call to `host:port` with no callsign reaches the host's first callsign (`*`)", .timeLimit(.minutes(1)))
    func anyCallsign() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network, callsigns: ["N1CALL-10", "N1CALL-11"])
        let client = try await client(network)
        let bare = address.drop { $0 != "@" }.dropFirst()
        try await client.tell(.connect(remote: String(bare), as: nil, bandwidth: nil, callSeconds: nil))
        let up = try #require(await client.nextLink())
        #expect(up.remote == "N1CALL-10")
        #expect(await gateway.events.next() == .incoming(remote: "KK4ODA", local: "N1CALL-10"))
    }

    @Test("a callsign the host does not hold is `NO refused`; so is a host that does not listen", .timeLimit(.minutes(1)))
    func refused() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        let wrong = address.replacingOccurrences(of: "N1CALL-10", with: "W1AW")
        try await client.tell(.connect(remote: wrong, as: nil, bandwidth: nil, callSeconds: nil))
        guard case .failed(_, let failure)? = await client.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("a wrong callsign was answered")
            return
        }
        #expect(failure.code == .refused)

        #expect(try await gateway.answersOK(.listen(false)))
        try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        guard case .failed(_, let notListening)? = await client.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("a host that does not listen answered")
            return
        }
        #expect(notListening.code == .refused)
    }

    @Test("a second call while a link is up is `NO busy` (RP-4 §9.5)", .timeLimit(.minutes(1)))
    func busy() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let first = try await client(network)
        try await first.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        _ = try #require(await first.nextLink())
        _ = try #require(await gateway.nextLink())

        let second = try await client(network, as: "W1AW")
        try await second.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        guard case .failed(_, let failure)? = await second.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("a busy host answered")
            return
        }
        #expect(failure.code == .busy)
    }

    @Test("a call to a port nobody listens on fails `refused`", .timeLimit(.minutes(1)))
    func connectionRefused() async throws {
        let client = try await client(InMemoryNetwork())
        try await client.tell(.connect(remote: "N1CALL@\(Self.host):8774", as: nil, bandwidth: nil, callSeconds: nil))
        guard case .failed(_, let failure)? = await client.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("a call with nobody to answer")
            return
        }
        #expect(failure.code == .refused)
    }

    @Test("a second connect, and a connect that is not the host's, are refused", .timeLimit(.minutes(1)))
    func connectErrors() async throws {
        let network = InMemoryNetwork()
        let (_, address) = try await gateway(network)
        let client = try await client(network)
        guard case .error(_, let notAuthorized, _)? = try await client.ask(.connect(remote: address, as: "W1AW", bandwidth: nil, callSeconds: nil)) else {
            Issue.record("a callsign that is not the host's")
            return
        }
        #expect(notAuthorized == .notAuthorized)
        guard case .error(_, let bandwidth, _)? = try await client.ask(.connect(remote: address, as: nil, bandwidth: 500, callSeconds: nil)) else {
            Issue.record("a bandwidth on TCP")
            return
        }
        #expect(bandwidth == .unsupported)
        guard case .error(_, let digipeater, _)? = try await client.ask(
            .connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil, via: ["N1DIG"])
        ) else {
            Issue.record("a digipeater taken")
            return
        }
        #expect(digipeater == .unsupported)
        guard case .error(_, let unmapped, _)? = try await client.ask(.connect(remote: "nowhere", as: nil, bandwidth: nil, callSeconds: nil)) else {
            Issue.record("a name no one mapped")
            return
        }
        #expect(unmapped == .refused)
    }

    @Test("a mapped name is called at what the operator mapped it to", .timeLimit(.minutes(1)))
    func mappedName() async throws {
        let network = InMemoryNetwork()
        let (_, address) = try await gateway(network)
        var settings = configuration(network)
        settings.names = ["gateway": address]
        let client = Station(settings)
        try await client.hello(as: ["KK4ODA"])
        try await client.tell(.connect(remote: "gateway", as: nil, bandwidth: nil, callSeconds: nil))
        #expect(await client.nextLink()?.remote == "N1CALL-10")
    }

    @Test("a name mapped to bare host:port calls the name itself; *@host:port is host:port (RP-4 §9.5)", .timeLimit(.minutes(1)))
    func mappedBareAddressAndAnyStar() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network, callsigns: ["RPTEST-1", "RPTEST-2"])
        let bare = String(address.drop { $0 != "@" }.dropFirst())
        var settings = configuration(network)
        settings.names = ["RPTEST-1": bare, "RPTEST-2": bare]

        let first = Station(settings)
        try await first.hello(as: ["KK4ODA"])
        try await first.tell(.connect(remote: "RPTEST-1", as: nil, bandwidth: nil, callSeconds: nil))
        let up = try #require(await first.nextLink())
        #expect(up.remote == "RPTEST-1")
        #expect(await gateway.events.next() == .incoming(remote: "KK4ODA", local: "RPTEST-1"))
        let answered = try #require(await gateway.nextLink())
        #expect(try await first.answersOK(.abort(link: up.link)))
        #expect(await first.events.next() == .disconnected(link: up.link, reason: .local, text: nil))
        #expect(await gateway.events.next() == .disconnected(link: answered.link, reason: .remote, text: nil))

        let second = Station(settings)
        try await second.hello(as: ["W1AW"])
        try await second.tell(.connect(remote: "RPTEST-2", as: nil, bandwidth: nil, callSeconds: nil))
        let secondUp = try #require(await second.nextLink())
        #expect(secondUp.remote == "RPTEST-2")
        #expect(await gateway.events.next() == .incoming(remote: "W1AW", local: "RPTEST-2"))
        let secondAnswered = try #require(await gateway.nextLink())
        #expect(try await second.answersOK(.abort(link: secondUp.link)))
        #expect(await second.events.next() == .disconnected(link: secondUp.link, reason: .local, text: nil))
        #expect(await gateway.events.next() == .disconnected(link: secondAnswered.link, reason: .remote, text: nil))

        let star = try await client(network)
        try await star.tell(.connect(remote: "*@\(bare)", as: nil, bandwidth: nil, callSeconds: nil))
        let starUp = try #require(await star.nextLink())
        #expect(starUp.remote == "RPTEST-1")
    }

    // MARK: - The other adapter says otherwise

    /// A listener on the network that does what the test tells it, in place of an adapter.
    private func rawPeer(_ network: InMemoryNetwork) async throws -> (any TCPListening, UInt16) {
        let listener = try await network.listen(port: 0, security: .plain, identity: nil)
        return (listener, listener.port)
    }

    @Test("a TLS listen without a certificate fails rather than falling back to plain TCP (RP-4 §9.5)")
    func tlsListenNeedsCertificate() async {
        let network = NetworkFramework()
        await #expect(throws: TCPConnectError.self) {
            _ = try await network.listen(port: 0, security: .system, identity: nil)
        }
        await #expect(throws: TCPConnectError.self) {
            _ = try await network.listen(port: 0, security: .pinned(sha256: Data(repeating: 0, count: 32)), identity: nil)
        }
    }

    @Test("listen with TLS and no serverIdentity is refused at the adapter (RP-4 §9.5)", .timeLimit(.minutes(1)))
    func listenRefusedWithoutTLSIdentity() async throws {
        let network = InMemoryNetwork()
        // InMemoryNetwork ignores security; exercise the adapter path that passes configuration through.
        var settings = configuration(network)
        settings.security = .system
        settings.serverIdentity = nil
        // Swap to NetworkFramework so the missing certificate is checked.
        settings.network = NetworkFramework(interface: .loopback)
        let station = Station(settings)
        _ = try await station.ask(.hello(lowest: 1, highest: 1, app: "test"))
        #expect(try await station.answersOK(.callsigns(["N1CALL-10"])))
        guard case .error(_, let code, _)? = try await station.ask(.listen(true)) else {
            Issue.record("listen should fail without a TLS certificate")
            return
        }
        #expect(code == .refused)
    }

    @Test("an adapter that does not answer in 30 s (here, 200 ms) fails the call `timeout`", .timeLimit(.minutes(1)))
    func timeout() async throws {
        let network = InMemoryNetwork()
        let (listener, port) = try await rawPeer(network)
        let client = Station(configuration(network, timeout: Self.quickTimeout))
        try await client.hello(as: ["KK4ODA"])
        try await client.tell(.connect(remote: "N1CALL@\(Self.host):\(port)", as: nil, bandwidth: nil, callSeconds: nil))
        guard case .failed(_, let failure)? = await client.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("no timeout")
            return
        }
        #expect(failure.code == .timeout)
        await listener.stop()
    }

    @Test("abort with no link ends the call under way: `failed` `aborted`", .timeLimit(.minutes(1)))
    func abortCall() async throws {
        let network = InMemoryNetwork()
        let (listener, port) = try await rawPeer(network)
        let client = try await client(network)
        let call = try await client.tell(.connect(remote: "N1CALL@\(Self.host):\(port)", as: nil, bandwidth: nil, callSeconds: nil))
        #expect(await client.events.next() == .ok(id: call))
        #expect(try await client.answersOK(.abort(link: nil)))
        guard case .failed(let id, let failure)? = await client.events.next() else {
            Issue.record("not aborted")
            return
        }
        #expect(id == call)
        #expect(failure.code == .aborted)
        guard case .error(_, let none, _)? = try await client.ask(.abort(link: nil)) else {
            Issue.record("nothing to abort")
            return
        }
        #expect(none == .notConnected)
        await listener.stop()
    }

    @Test("what the other adapter sends after OK, in the same piece, is the link's first bytes; its close is `remote`", .timeLimit(.minutes(1)))
    func bytesAfterOpening() async throws {
        let network = InMemoryNetwork()
        let (listener, port) = try await rawPeer(network)
        let client = try await client(network)
        let id = try await client.tell(.connect(remote: "N1CALL@\(Self.host):\(port)", as: nil, bandwidth: nil, callSeconds: nil))
        let peer = try #require(await listener.connections.first { _ in true })
        var incoming = peer.incoming.makeAsyncIterator()
        #expect(await incoming.next() == RPTCPOpening.line(for: .init(caller: "KK4ODA", called: "N1CALL")))
        try await peer.write(Data("OK N1CALL\nfirst".utf8))
        #expect(await client.events.next() == .ok(id: id))
        let up = try #require(await client.nextLink())
        #expect(await client.events.next() == .received(link: up.link, data: Data("first".utf8)))
        await peer.close()
        #expect(await client.events.next() == .disconnected(link: up.link, reason: .remote, text: nil))
        await listener.stop()
    }

    @Test("an answer that is not OK or NO fails the call `refused`", .timeLimit(.minutes(1)))
    func garbledAnswer() async throws {
        let network = InMemoryNetwork()
        let (listener, port) = try await rawPeer(network)
        let client = try await client(network)
        try await client.tell(.connect(remote: "N1CALL@\(Self.host):\(port)", as: nil, bandwidth: nil, callSeconds: nil))
        let peer = try #require(await listener.connections.first { _ in true })
        try await peer.write(Data("HTTP/1.1 400 Bad Request\n".utf8))
        guard case .failed(_, let failure)? = await client.events.next(where: { if case .failed = $0 { true } else { false } }) else {
            Issue.record("a web server answered")
            return
        }
        #expect(failure.code == .refused)
        await listener.stop()
    }

    @Test("a caller whose line is not RPTCP 1 is hung up on, and a NO busy answer is a NO line", .timeLimit(.minutes(1)))
    func garbledCall() async throws {
        let network = InMemoryNetwork()
        let (gateway, _) = try await gateway(network)
        let port = try #require(await gateway.adapter.listeningPort)
        let remote = try #require(RPTCPRemote("host:\(port)"))
        let wire = try await network.connect(to: remote, security: .plain)
        try await wire.write(Data("GET / HTTP/1.1\n".utf8))
        var incoming = wire.incoming.makeAsyncIterator()
        #expect(await incoming.next() == nil)

        let polite = try await network.connect(to: remote, security: .plain)
        try await polite.write(RPTCPOpening.line(for: .init(caller: "W1AW", called: "N9ZZZ")))
        var answers = polite.incoming.makeAsyncIterator()
        #expect(await answers.next() == RPTCPOpening.line(for: .declined(code: .refused)))
    }

    @Test("close ends the call and the link, and the events end", .timeLimit(.minutes(1)))
    func close() async throws {
        let network = InMemoryNetwork()
        let (gateway, address) = try await gateway(network)
        let client = try await client(network)
        try await client.tell(.connect(remote: address, as: nil, bandwidth: nil, callSeconds: nil))
        _ = try #require(await client.nextLink())
        let answered = try #require(await gateway.nextLink())
        await client.adapter.close()
        #expect(await gateway.events.next() == .disconnected(link: answered.link, reason: .remote, text: nil))
        await gateway.adapter.close()
        #expect(await gateway.events.next() == nil)
        await #expect(throws: ModemHostError.closed) {
            try await gateway.adapter.submit(RPMIRequestMessage(id: 99, request: .status))
        }
    }
}
