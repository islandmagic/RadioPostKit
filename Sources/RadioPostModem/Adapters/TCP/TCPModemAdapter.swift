// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What a `TCPModemAdapter` is told by its operator (RP-4 §9.5).
public struct TCPModemConfiguration: Sendable {
    /// The network the adapter calls and listens on.
    public var network: any TCPNetwork
    /// The port that takes calls from other adapters (RP-4 §9.5: 8774 by default).
    public var port: UInt16
    /// Plain TCP on an amateur mesh network; TLS on the Internet.
    public var security: TCPSecurity
    /// A TLS server's certificate and key. Required when `security` is not `.plain` and the host
    /// listens: plain TCP is never the fallback for want of a certificate (RP-4 §9.5).
    public var serverIdentity: TLSServerIdentity?
    /// Names the operator maps to `CALLSIGN@host:port` or `host:port` (RP-4 §9.5).
    public var names: [String: String]
    /// How long an opening line may take before the call fails `timeout` (RP-4 §9.5: 30 seconds).
    public var openingTimeout: Duration
    /// The modem's name in `hello`.
    public var modem: String

    public init(
        network: any TCPNetwork = NetworkFramework(),
        port: UInt16 = RPTCPOpening.defaultPort,
        security: TCPSecurity = .plain,
        serverIdentity: TLSServerIdentity? = nil,
        names: [String: String] = [:],
        openingTimeout: Duration = .seconds(RPTCPOpening.timeoutSeconds),
        modem: String = "RadioPost TCP"
    ) {
        self.network = network
        self.port = port
        self.security = security
        self.serverIdentity = serverIdentity
        self.names = names
        self.openingTimeout = openingTimeout
        self.modem = modem
    }
}

/// Reads a transport's bytes in order, first for the opening line and then for the link's own.
/// One connection's task reads it, one call at a time, which is why it is safe to share.
private final class IncomingReader: @unchecked Sendable {
    private var iterator: AsyncStream<Data>.Iterator

    init(_ stream: AsyncStream<Data>) {
        iterator = stream.makeAsyncIterator()
    }

    func next() async -> Data? {
        await iterator.next()
    }
}

/// The TCP adapter of RP-4 §9.5, for the Internet, amateur mesh networks (AREDN), and tests: an
/// in-process `ModemAdapter` that carries a link over a TCP connection to another adapter.
///
/// No callsign is keyed and no band rules apply (`regulatory` false); there is no radio, so no
/// dial. `delivery` is false: TCP says when bytes have left, not when the other host holds them.
/// It serves one host with the modem to itself (`shared` false), and one link at a time.
///
/// Before any of the hosts' bytes the two adapters agree to the link in one line each (`RPTCPOpening`).
/// After the lines the link carries the hosts' bytes as they are, both ways. Either side closing it
/// is the other's `disconnected` `remote`.
public actor TCPModemAdapter: ModemAdapter {
    /// The links' names: this and a count from 1.
    private static let linkPrefix = "t"

    private struct ActiveLink {
        let serial: Int
        let name: String
        let remote: String
        let local: String
        let direction: RPMIDirection
        let transport: any ByteTransport
        let queue: AsyncStream<Data>.Continuation
        var pending = 0
    }

    private struct PendingCall {
        let serial: Int
        let id: RPMIIdentifier?
        var task: Task<Void, Never>?
        var transport: (any ByteTransport)?
        var timedOut = false
    }

    public nonisolated let events: AsyncStream<RPMIEvent>

    private let sink: AsyncStream<RPMIEvent>.Continuation
    private let configuration: TCPModemConfiguration
    private var helloSaid = false
    private var callsigns: [String] = []
    private var listening = false
    private var listener: (any TCPListening)?
    private var acceptor: Task<Void, Never>?
    private var link: ActiveLink?
    private var call: PendingCall?
    private var serials = 0
    private var closed = false

    public init(configuration: TCPModemConfiguration = TCPModemConfiguration()) {
        self.configuration = configuration
        (events, sink) = AsyncStream.makeStream(of: RPMIEvent.self)
    }

    /// The port that takes calls, once the host has turned `listen` on.
    public var listeningPort: UInt16? {
        listener?.port
    }

    private var caps: RPMICaps {
        RPMICaps(bandwidths: [], maxLinks: 1, delivery: false, broadcast: false, quality: false, busy: false, regulatory: false)
    }

    // MARK: - Requests

    public func submit(_ message: RPMIRequestMessage) async throws {
        guard !closed else { throw ModemHostError.closed }
        let id = message.id
        if !helloSaid, case .hello = message.request {} else if !helloSaid {
            refuse(.refused, "hello first", id: id)
            return
        }
        // A program builds its requests in values RP-4 §4 may not allow, such as a `within_s` of 0.
        if let problem = Self.problem(with: message) {
            refuse(.malformed, problem.text, id: id)
            return
        }
        switch message.request {
        case .hello(let lowest, let highest, _): hello(lowest: lowest, highest: highest, id: id)
        case .callsigns(let wanted): setCallsigns(wanted, id: id)
        case .listen(let on): await listen(on, id: id)
        case .connect(let remote, let local, let bandwidth, _, let via):
            connect(remote: remote, as: local, bandwidth: bandwidth, via: via, id: id)
        case .send(let name, let data, _): send(data, link: name, id: id)
        case .disconnect(let name): disconnect(link: name, id: id)
        case .abort(let name): await abort(link: name, id: id)
        case .status: status(id: id)
        case .broadcast, .dial, .tune, .scan, .tone, .stations, .beacon:
            refuse(.unsupported, "no \(message.request.op) on a TCP link", id: id)
        }
    }

    /// What RP-4 §4 finds wrong with a request's members. A `send` has none a value can get wrong, and
    /// is not written out to be read again.
    private static func problem(with message: RPMIRequestMessage) -> RPMIMemberProblem? {
        if case .send = message.request { return nil }
        do throws(RPMIMemberProblem) {
            _ = try RPMIRequestMessage(message: message.message)
            return nil
        } catch {
            return error
        }
    }

    /// The host leaves: its call and its link end, and it listens no more (RP-4 §1.1).
    public func close() async {
        guard !closed else { return }
        closed = true
        let pending = call
        call = nil
        pending?.task?.cancel()
        await pending?.transport?.close()
        let active = link
        link = nil
        active?.queue.finish()
        await active?.transport.close()
        acceptor?.cancel()
        await listener?.stop()
        sink.finish()
    }

    private func answerOK(_ id: RPMIIdentifier?) {
        if let id { sink.yield(.ok(id: id)) }
    }

    private func refuse(_ code: RPMIErrorCode, _ text: String, id: RPMIIdentifier?) {
        sink.yield(.error(id: id, code: code, text: text))
    }

    private func hello(lowest: Int, highest: Int, id: RPMIIdentifier?) {
        guard RPMIWire.speaks(lowest: lowest, highest: highest) else {
            refuse(.unsupportedVersion, "this adapter speaks \(RPMIWire.version)", id: id)
            closeAfterRefusal()
            return
        }
        helloSaid = true
        sink.yield(.hello(id: id, version: RPMIWire.version, modem: configuration.modem, caps: caps))
    }

    /// RP-4 §3: an adapter closes the connection of a host it has turned away.
    private func closeAfterRefusal() {
        closed = true
        sink.finish()
    }

    private func setCallsigns(_ wanted: [String], id: RPMIIdentifier?) {
        callsigns = wanted
        answerOK(id)
    }

    private func listen(_ on: Bool, id: RPMIIdentifier?) async {
        guard !callsigns.isEmpty else {
            refuse(.refused, "no callsigns yet", id: id)
            return
        }
        if on, listener == nil {
            do {
                try await startListener()
            } catch {
                refuse(.refused, "cannot take port \(configuration.port): \(error)", id: id)
                return
            }
        }
        listening = on
        answerOK(id)
    }

    private func startListener() async throws {
        let taken = try await configuration.network.listen(
            port: configuration.port,
            security: configuration.security,
            identity: configuration.serverIdentity
        )
        listener = taken
        acceptor = Task {
            for await transport in taken.connections {
                Task { await self.accept(transport) }
            }
        }
    }

    private func status(id: RPMIIdentifier?) {
        let links = link.map { [RPMILinkStatus(link: $0.name, remote: $0.remote, direction: $0.direction, queued: $0.pending)] } ?? []
        sink.yield(.status(id: id, RPMIStatus(listening: listening, callsigns: callsigns, busy: false, links: links)))
    }

    // MARK: - Calling

    private func connect(
        remote text: String, as requested: String?, bandwidth: Int?, via: [String], id: RPMIIdentifier?
    ) {
        guard let first = callsigns.first else {
            refuse(.refused, "no callsigns yet", id: id)
            return
        }
        let local = requested ?? first
        guard callsigns.contains(local) else {
            refuse(.notAuthorized, "\(local) is not this host's", id: id)
            return
        }
        guard bandwidth == nil else {
            refuse(.unsupported, "no bandwidths on a TCP link", id: id)
            return
        }
        guard via.isEmpty else {
            refuse(.unsupported, "no digipeaters on a TCP link", id: id)
            return
        }
        guard link == nil, call == nil else {
            refuse(.busy, "a link or a call is up", id: id)
            return
        }
        guard let remote = RPTCPRemote(text, names: configuration.names) else {
            refuse(.refused, "\(text) is not CALLSIGN@host:port or host:port", id: id)
            return
        }
        answerOK(id)
        serials += 1
        let serial = serials
        var pending = PendingCall(serial: serial, id: id)
        pending.task = Task { await self.place(serial, to: remote, as: local) }
        call = pending
    }

    /// The caller's side of RP-4 §9.5: connect, send the line, read `OK` or `NO`.
    private func place(_ serial: Int, to remote: RPTCPRemote, as local: String) async {
        let transport: any ByteTransport
        do {
            transport = try await configuration.network.connect(to: remote, security: configuration.security)
        } catch {
            fail(serial, .refused, "\(error)")
            return
        }
        guard call?.serial == serial else {
            await transport.close()
            return
        }
        call?.transport = transport
        let incoming = IncomingReader(transport.incoming)
        do {
            try await transport.write(RPTCPOpening.line(for: .init(caller: local, called: remote.called)))
        } catch {
            fail(serial, .refused, "the connection closed")
            return
        }
        let reading = await readOpening(from: incoming, on: transport, serial: serial)
        guard let pending = call, pending.serial == serial else {
            await transport.close()
            return
        }
        guard case .line(let line, let rest)? = reading else {
            fail(serial, pending.timedOut ? .timeout : .refused, pending.timedOut ? "no answer" : "the connection closed")
            await transport.close()
            return
        }
        switch RPTCPOpening.readAnswer(line) {
        case .accepted(let callsign)?:
            call = nil
            let up = openLink(transport, remote: callsign, local: local, direction: .outgoing)
            sink.yield(.connected(id: pending.id, link: up.link))
            await pump(up.serial, first: rest, from: incoming)
        case .declined(let code)?:
            fail(serial, code, "refused by \(remote.host)")
            await transport.close()
        case nil:
            fail(serial, .refused, "not an RPTCP answer")
            await transport.close()
        }
    }

    /// The opening line, in at most `openingTimeout`: a transport closed before it, or a line that
    /// is too long, ends the call.
    private func readOpening(
        from incoming: IncomingReader, on transport: any ByteTransport, serial: Int
    ) async -> RPTCPOpeningReader.Result? {
        let timeout = configuration.openingTimeout
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await self.openingTimedOut(serial, transport: transport)
        }
        defer { watchdog.cancel() }
        var reader = RPTCPOpeningReader()
        while let bytes = await incoming.next() {
            if let result = reader.push(bytes) { return result == .refused ? nil : result }
        }
        return nil
    }

    private func openingTimedOut(_ serial: Int, transport: any ByteTransport) async {
        if call?.serial == serial { call?.timedOut = true }
        await transport.close()
    }

    private func fail(_ serial: Int, _ code: RPMIErrorCode, _ text: String) {
        guard let pending = call, pending.serial == serial else { return }
        call = nil
        sink.yield(.failed(id: pending.id, RPMIFailure(code: code, text: text)))
    }

    // MARK: - Answering

    /// The called side of RP-4 §9.5: read the line, then `OK` if the host listens and holds the
    /// callsign called and has no link or call up, else `NO` with `refused` or `busy`.
    private func accept(_ transport: any ByteTransport) async {
        serials += 1
        let serial = serials
        let incoming = IncomingReader(transport.incoming)
        guard case .line(let line, let rest)? = await readOpening(from: incoming, on: transport, serial: serial),
              let called = RPTCPOpening.readCall(line)
        else {
            await transport.close()
            return
        }
        let callsign = called.called == RPTCPOpening.anyStation
            ? callsigns.first : callsigns.first { $0 == called.called }
        guard !closed, helloSaid, listening, let callsign else {
            await decline(.refused, on: transport)
            return
        }
        guard link == nil, call == nil else {
            await decline(.busy, on: transport)
            return
        }
        let up = openLink(transport, remote: called.caller, local: callsign, direction: .incoming)
        do {
            try await transport.write(RPTCPOpening.line(for: .accepted(callsign: callsign)))
        } catch {
            finishLink(up.serial, reason: .failure)
            return
        }
        guard link?.serial == up.serial else { return }
        sink.yield(.incoming(remote: called.caller, local: callsign))
        sink.yield(.connected(id: nil, link: up.link))
        await pump(up.serial, first: rest, from: incoming)
    }

    private func decline(_ code: RPMIErrorCode, on transport: any ByteTransport) async {
        try? await transport.write(RPTCPOpening.line(for: .declined(code: code)))
        await transport.close()
    }

    // MARK: - The link

    private func openLink(
        _ transport: any ByteTransport, remote: String, local: String, direction: RPMIDirection
    ) -> (serial: Int, link: RPMILink) {
        serials += 1
        let (queue, writes) = AsyncStream.makeStream(of: Data.self)
        let active = ActiveLink(
            serial: serials, name: "\(Self.linkPrefix)\(serials)", remote: remote, local: local,
            direction: direction, transport: transport, queue: writes
        )
        link = active
        Task { await self.write(from: queue, on: active.serial, to: transport) }
        return (active.serial, RPMILink(link: active.name, remote: remote, local: local, direction: direction))
    }

    /// Writes what the host queued, in order. Once `disconnect` has closed the queue and it has
    /// drained, the link ends `local`.
    private func write(from queue: AsyncStream<Data>, on serial: Int, to transport: any ByteTransport) async {
        for await chunk in queue {
            guard link?.serial == serial else { return }
            do {
                try await transport.write(chunk)
            } catch {
                finishLink(serial, reason: .failure)
                return
            }
            drained(chunk.count, on: serial)
        }
        finishLink(serial, reason: .local)
    }

    private func drained(_ count: Int, on serial: Int) {
        guard link?.serial == serial, let active = link else { return }
        link?.pending = active.pending - count
        sink.yield(.queued(link: active.name, bytes: active.pending - count))
    }

    /// The hosts' bytes, as the other side wrote them: from the opening line's `rest`, then the
    /// stream, until the other side closes (`remote`).
    private func pump(_ serial: Int, first rest: Data, from incoming: IncomingReader) async {
        if !rest.isEmpty { deliver(rest, on: serial) }
        while let bytes = await incoming.next() {
            deliver(bytes, on: serial)
        }
        finishLink(serial, reason: .remote)
    }

    private func deliver(_ data: Data, on serial: Int) {
        guard let active = link, active.serial == serial else { return }
        sink.yield(.received(link: active.name, data: data))
    }

    /// The link is gone: told once, whoever ended it.
    private func finishLink(_ serial: Int, reason: RPMIDisconnectReason) {
        guard let active = link, active.serial == serial else { return }
        link = nil
        active.queue.finish()
        sink.yield(.disconnected(link: active.name, reason: reason, text: nil))
        let transport = active.transport
        Task { await transport.close() }
    }

    private func send(_ data: Data, link name: String, id: RPMIIdentifier?) {
        guard let active = link, active.name == name else {
            refuse(.notConnected, "no such link of this host's", id: id)
            return
        }
        answerOK(id)
        link?.pending = active.pending + data.count
        sink.yield(.queued(link: name, bytes: active.pending + data.count))
        active.queue.yield(data)
    }

    private func disconnect(link name: String, id: RPMIIdentifier?) {
        guard let active = link, active.name == name else {
            refuse(.notConnected, "no such link of this host's", id: id)
            return
        }
        answerOK(id)
        active.queue.finish()
    }

    private func abort(link name: String?, id: RPMIIdentifier?) async {
        if let name {
            guard let active = link, active.name == name else {
                refuse(.notConnected, "no such link of this host's", id: id)
                return
            }
            answerOK(id)
            finishLink(active.serial, reason: .local)
            return
        }
        guard let pending = call else {
            refuse(.notConnected, "no call under way", id: id)
            return
        }
        call = nil
        pending.task?.cancel()
        answerOK(id)
        sink.yield(.failed(id: pending.id, RPMIFailure(code: .aborted, text: "the host aborted")))
        await pending.transport?.close()
    }
}
