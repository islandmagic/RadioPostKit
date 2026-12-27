// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What went wrong between a host and its adapter.
public enum ModemHostError: Error, Sendable, Hashable {
    /// The adapter answered the request with `error` (RP-4 §5, §7).
    case adapter(code: RPMIErrorCode, text: String?)
    /// A call the host placed ended without a link (RP-4 §5 `failed`).
    case callFailed(RPMIFailure)
    /// The adapter closed the host's connection (RP-4 §2.1, §3), or the host did.
    case closed
    /// The adapter's answer was not the kind the request expects.
    case unexpectedAnswer(String)
    /// A session is already being carried on this host's events (the stream has one reader).
    case alreadyCarrying
}

/// What the adapter said to `hello` (RP-4 §3).
public struct RPMIHello: Sendable, Hashable {
    public var version: Int
    public var modem: String
    public var caps: RPMICaps

    public init(version: Int, modem: String, caps: RPMICaps) {
        self.version = version
        self.modem = modem
        self.caps = caps
    }
}

/// The scan as the adapter runs it (RP-4 §4.2).
public struct RPMIScan: Sendable, Hashable {
    public var dials: [Int]
    /// How long a call's tries must keep starting for one of the dials to be heard, in seconds.
    public var scanSeconds: Int?

    public init(dials: [Int], scanSeconds: Int?) {
        self.dials = dials
        self.scanSeconds = scanSeconds
    }
}

/// A host's side of RPMI over any `ModemAdapter`: requests numbered on one connection and answered
/// by `id` (RP-4 §2), and everything else the adapter says handed on as `events` (§5).
///
/// Answers (`ok`, `error`, and the `hello`, `status`, `dial`, `scan` and `stations` that carry the
/// request's `id`) go to the request that asked. `connected` and `failed` carrying a `connect`'s `id` also go
/// to it, and, as every other event does, stay on `events` too, so a `Carrier` sees its link come
/// up.
public actor ModemHost {
    /// What the adapter says besides the answers to requests. One reader.
    public nonisolated let events: AsyncStream<RPMIEvent>

    private let eventSink: AsyncStream<RPMIEvent>.Continuation
    private let adapter: any ModemAdapter
    private var builder = RPMIRequestBuilder()
    private var answers = Mailbox()
    private var calls = Mailbox()
    private var reader: Task<Void, Never>?
    private var carrying = false
    private var finished = false

    /// What the adapter said to `hello`, once it has.
    public private(set) var hello: RPMIHello?

    /// Whether a session is being carried now.
    public var isCarrying: Bool {
        carrying
    }

    public init(adapter: any ModemAdapter) {
        self.adapter = adapter
        (events, eventSink) = AsyncStream.makeStream(of: RPMIEvent.self)
    }

    // MARK: - Opening and closing

    /// Says `hello` (RP-4 §3) and returns what the modem is. Call it first.
    @discardableResult
    public func hello(app: String) async throws -> RPMIHello {
        startReading()
        let answer = try await ask(.hello(lowest: RPMIWire.version, highest: RPMIWire.version, app: app))
        guard case .hello(_, let version, let modem, let caps) = answer else {
            throw ModemHostError.unexpectedAnswer("hello")
        }
        let said = RPMIHello(version: version, modem: modem, caps: caps)
        hello = said
        return said
    }

    /// The host leaves: its callsigns, its call and its links go with it (RP-4 §1.1).
    public func close() async {
        await adapter.close()
        finish()
    }

    // MARK: - Requests

    /// The callsigns this host answers to and calls as; the first is the default. `claimed` if
    /// another program holds one (§1.1).
    public func setCallsigns(_ callsigns: [String]) async throws {
        try await askOK(.callsigns(callsigns))
    }

    /// Whether calls to this host's callsigns are answered.
    public func listen(_ on: Bool) async throws {
        try await askOK(.listen(on))
    }

    /// Calls `remote` and returns the link once it is up (RP-4 §4). Throws `callFailed` when the call
    /// ends without one, and `CancellationError` when the caller cancels (the call is aborted).
    ///
    /// `via` names the digipeaters the call goes through. More than the modem's `caps.via` is refused
    /// here as `unsupported`: an adapter older than `via` would ignore it and call direct.
    public func connect(
        remote: String, as callsign: String? = nil, bandwidth: Int? = nil, callSeconds: Int? = nil,
        via: [String] = []
    ) async throws -> RPMILink {
        guard via.count <= hello?.caps.via ?? 0 else {
            throw ModemHostError.adapter(code: .unsupported, text: "no call through \(via.count) digipeaters on this modem")
        }
        startReading()
        let message = builder.message(for: .connect(
            remote: remote, as: callsign, bandwidth: bandwidth, callSeconds: callSeconds, via: via
        ))
        guard let id = message.id else { throw ModemHostError.unexpectedAnswer("connect") }
        answers.reserve(id)
        calls.reserve(id)
        do {
            try await adapter.submit(message)
            _ = try await wait(on: .answers, for: id)
            switch try await wait(on: .calls, for: id) {
            case .connected(_, let link):
                return link
            case .failed(_, let failure):
                throw ModemHostError.callFailed(failure)
            default:
                throw ModemHostError.unexpectedAnswer("connect")
            }
        } catch is CancellationError {
            abortCall()
            throw CancellationError()
        } catch {
            answers.release(id)
            calls.release(id)
            throw error
        }
    }

    /// Closes a link in order: what is queued goes first.
    public func disconnect(link: String) async throws {
        try await askOK(.disconnect(link: link))
    }

    /// Ends a link, or with none the call under way, now.
    public func abort(link: String? = nil) async throws {
        try await askOK(.abort(link: link))
    }

    /// Queues bytes on a link. Its answers are events: `queued`, and with a `ref`, `delivered`.
    public func send(link: String, data: Data, ref: RPMIIdentifier? = nil) async throws {
        startReading()
        try await adapter.submit(builder.message(for: .send(link: link, data: data, ref: ref)))
    }

    /// A frame to everyone listening (RP-4 §6); `broadcast-sent` follows as an event. An answer to a
    /// broadcast names the dial that one was heard on.
    public func broadcast(_ data: Data, ref: RPMIIdentifier? = nil, dialHz: Int? = nil) async throws {
        try await askOK(.broadcast(data: data, ref: ref, dialHz: dialHz))
    }

    public func status() async throws -> RPMIStatus {
        guard case .status(_, let status) = try await ask(.status) else {
            throw ModemHostError.unexpectedAnswer("status")
        }
        return status
    }

    /// The radio's dial in hertz (RP-4 §4.1).
    public func dial() async throws -> Int {
        guard case .dial(_, let dialHz) = try await ask(.dial) else { throw ModemHostError.unexpectedAnswer("dial") }
        return dialHz
    }

    /// Sets the radio's dial (RP-4 §4.1).
    public func tune(dialHz: Int) async throws {
        try await askOK(.tune(dialHz: dialHz))
    }

    /// Listens on each dial in turn, the first the home; none stops the scan (RP-4 §4.2), and sends
    /// the radio home unless `stay`.
    @discardableResult
    public func scan(dials: [Int], stay: Bool = false) async throws -> RPMIScan {
        guard case .scan(_, let said, let scanSeconds, _) = try await ask(.scan(dials: dials, stay: stay)) else {
            throw ModemHostError.unexpectedAnswer("scan")
        }
        return RPMIScan(dials: said, scanSeconds: scanSeconds)
    }

    /// Keys a steady tone for an antenna tuner; 0 stops one (RP-4 §4.3).
    public func tone(seconds: Int) async throws {
        try await askOK(.tone(seconds: seconds))
    }

    /// The stations the modem has heard, the most recently heard first (RP-4 §4.4).
    public func stations() async throws -> [RPMIHeard] {
        guard case .stations(_, let stations) = try await ask(.stations) else {
            throw ModemHostError.unexpectedAnswer("stations")
        }
        return stations
    }

    /// Sends one beacon (RP-4 §4.4): returns once the modem has taken it; `beaconSent` follows as an
    /// event once it has gone, or will not.
    public func beacon(_ beacon: RPMIBeacon = RPMIBeacon()) async throws {
        try await askOK(.beacon(beacon))
    }

    /// Any request, and what the adapter answers: `ok`, or the answer that carries its `id`.
    /// `error` is thrown.
    public func request(_ request: RPMIRequest) async throws -> RPMIEvent {
        startReading()
        return try await ask(request)
    }

    // MARK: - Carrying a session

    /// Carries one RP-3 session over this host's events until its link has come and gone, or the
    /// caller cancels (then the link is aborted and the engine told it broke). Engine events come
    /// to `report` as they happen. Returns the carrier, whose engine holds what is left to know.
    ///
    /// Begin it before the call is placed, or after: events wait on the stream until read.
    public func carry<Engine: LinkEngine>(
        _ session: Carrier<Engine>,
        report: @Sendable (Engine.Event) -> Void = { _ in }
    ) async throws -> Carrier<Engine> {
        guard !carrying else { throw ModemHostError.alreadyCarrying }
        carrying = true
        defer { carrying = false }
        startReading()
        var carrier = session
        for await event in events {
            let step = carrier.handle(event)
            step.sessionEvents.forEach(report)
            try await write(step.requests)
            if carrier.isEnded { return carrier }
        }
        let step = carrier.abandon()
        step.sessionEvents.forEach(report)
        try? await write(step.requests)
        return carrier
    }

    private func write(_ requests: [RPMIRequest]) async throws {
        for request in requests {
            try await adapter.submit(builder.message(for: request))
        }
    }

    // MARK: - Answers

    @discardableResult
    private func ask(_ request: RPMIRequest) async throws -> RPMIEvent {
        let message = builder.message(for: request)
        guard let id = message.id else { throw ModemHostError.unexpectedAnswer(request.op) }
        answers.reserve(id)
        do {
            try await adapter.submit(message)
        } catch {
            answers.release(id)
            throw error
        }
        return try await wait(on: .answers, for: id)
    }

    /// A request whose whole answer is `ok`.
    private func askOK(_ request: RPMIRequest) async throws {
        guard case .ok = try await ask(request) else { throw ModemHostError.unexpectedAnswer(request.op) }
    }

    private enum Waiting {
        case answers, calls
    }

    /// Waits for what the mailbox gets for `id`. The caller can cancel. An `error` is thrown.
    private func wait(on waiting: Waiting, for id: RPMIIdentifier) async throws -> RPMIEvent {
        let event: RPMIEvent = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                switch waiting {
                case .answers: answers.wait(continuation, for: id)
                case .calls: calls.wait(continuation, for: id)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiting(on: waiting, for: id) }
        }
        if case .error(_, let code, let text) = event {
            throw ModemHostError.adapter(code: code, text: text)
        }
        return event
    }

    private func cancelWaiting(on waiting: Waiting, for id: RPMIIdentifier) {
        switch waiting {
        case .answers: answers.cancel(id)
        case .calls: calls.cancel(id)
        }
    }

    private func abortCall() {
        let message = builder.message(for: .abort(link: nil))
        let adapter = self.adapter
        Task { try? await adapter.submit(message) }
    }

    // MARK: - Reading the adapter

    private func startReading() {
        guard reader == nil, !finished else { return }
        let stream = adapter.events
        reader = Task { [weak self] in
            for await event in stream {
                await self?.route(event)
            }
            await self?.finish()
        }
    }

    private func route(_ event: RPMIEvent) {
        switch event {
        case .ok(let id):
            _ = answers.deliver(event, for: id)
        case .hello(let id?, _, _, _), .status(let id?, _), .dial(let id?, _), .scan(let id?, _, _, _),
             .stations(let id?, _):
            if !answers.deliver(event, for: id) { eventSink.yield(event) }
        case .error(let id?, _, _):
            if !answers.deliver(event, for: id) { eventSink.yield(event) }
        case .connected(let id?, _), .failed(let id?, _):
            _ = calls.deliver(event, for: id)
            eventSink.yield(event)
        default:
            eventSink.yield(event)
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        reader?.cancel()
        answers.failAll(ModemHostError.closed)
        calls.failAll(ModemHostError.closed)
        eventSink.finish()
    }
}

/// Where answers wait for the request that asked, by `id`: an answer may come before its request
/// has begun to wait, and the waiter may be cancelled.
private struct Mailbox {
    private enum Slot {
        case empty
        case arrived(RPMIEvent)
        case waiting(CheckedContinuation<RPMIEvent, any Error>)
        case cancelled
    }

    private var slots: [RPMIIdentifier: Slot] = [:]
    private var failure: (any Error)?

    mutating func reserve(_ id: RPMIIdentifier) {
        slots[id] = .empty
    }

    mutating func release(_ id: RPMIIdentifier) {
        slots[id] = nil
    }

    /// Whether the event was for a waiter; if not, the host passes it on as an event.
    mutating func deliver(_ event: RPMIEvent, for id: RPMIIdentifier) -> Bool {
        switch slots[id] {
        case .empty:
            slots[id] = .arrived(event)
            return true
        case .waiting(let continuation):
            slots[id] = nil
            continuation.resume(returning: event)
            return true
        case .cancelled:
            slots[id] = nil
            return true
        case .arrived, nil:
            return false
        }
    }

    mutating func wait(_ continuation: CheckedContinuation<RPMIEvent, any Error>, for id: RPMIIdentifier) {
        switch slots[id] {
        case .arrived(let event):
            slots[id] = nil
            continuation.resume(returning: event)
        case .cancelled:
            slots[id] = nil
            continuation.resume(throwing: CancellationError())
        case .empty where failure == nil:
            slots[id] = .waiting(continuation)
        case .empty:
            slots[id] = nil
            continuation.resume(throwing: failure ?? ModemHostError.closed)
        case .waiting, nil:
            continuation.resume(throwing: ModemHostError.unexpectedAnswer("no request waits for \(id)"))
        }
    }

    mutating func cancel(_ id: RPMIIdentifier) {
        switch slots[id] {
        case .waiting(let continuation):
            slots[id] = nil
            continuation.resume(throwing: CancellationError())
        case .empty:
            slots[id] = .cancelled
        default:
            break
        }
    }

    /// Nothing more will come: waiters fail, but an answer that arrived before the close is kept for
    /// the request that has yet to read it.
    mutating func failAll(_ error: any Error) {
        failure = error
        for (id, slot) in slots {
            if case .waiting(let continuation) = slot {
                slots[id] = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
