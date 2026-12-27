// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Joins one RP-3 session to one RPMI link (RP-3 §1, RP-4 §5).
///
/// Sans-IO, like the session engines: the program hands it each event from its adapter and writes
/// the requests it returns. It takes the first `connected` it is shown as its link (the one with
/// `call`'s `id`, when it has one) and ignores events about other links.
///
/// * Each transmission is one `send` whose `ref` is `t` and the transmission's number in the session
///   (RP-3 §5.7: the stations take turns, the caller first, so the caller's are odd and the
///   called station's even).
/// * What arrives in `received` keeps no `send` boundaries (RP-4 §5): the carrier hands the bytes to
///   the engine in order, whatever their pieces, and the engine's framing joins them.
/// * The caller hangs up with `disconnect` once its engine is over and the adapter holds nothing
///   queued, so that what it sent has gone (RP-3 §8).
/// * Either side ends the link after [`Silence`] of `quiet` with nothing arriving (RP-3 §8).
public struct Carrier<Engine: LinkEngine>: Sendable {
    /// Why the carrier is done.
    public enum Ending: Sendable, Hashable {
        /// The link was up and is gone.
        case disconnected(RPMIDisconnectReason)
        /// The call never made a link: `timeout`, `refused`, `busy` or `aborted`.
        case callFailed(RPMIErrorCode)
        /// The engine could not make its first transmission.
        case engineFailed(String)
        /// Nothing arrived for `quiet` while the modem was not receiving (RP-3 §8).
        case silence
    }

    /// What one event led to: the requests to write to the adapter, and what the engine reported.
    public struct Step: Sendable {
        public var requests: [RPMIRequest] = []
        public var sessionEvents: [Engine.Event] = []
    }

    /// The `ref` of a transmission: `t` and its number (RP-3 §5.7).
    public static func reference(forTransmission number: Int) -> RPMIIdentifier {
        .string("t\(number)")
    }

    public private(set) var engine: Engine
    /// The `connect`'s `id`, for a carrier that places the call; its `connected` carries it.
    public let call: RPMIIdentifier?
    /// How long with nothing arriving ends the session (RP-3 §8).
    public let quiet: TimeInterval
    /// The link, once up.
    public private(set) var link: String?
    public private(set) var ending: Ending?

    private var isCaller = false
    private var transmissions = 0
    private var queued = 0
    private var hangingUp = false
    private var silence = Silence()

    public init(
        engine: Engine,
        call: RPMIIdentifier? = nil,
        quiet: TimeInterval = Silence.defaultQuiet
    ) {
        self.engine = engine
        self.call = call
        self.quiet = quiet
    }

    /// Whether the link has come and gone, or the call failed.
    public var isEnded: Bool {
        ending != nil
    }

    /// One event from the adapter, at the wall clock.
    public mutating func handle(_ event: RPMIEvent) -> Step {
        handle(event, at: Date().timeIntervalSinceReferenceDate)
    }

    /// One event from the adapter, observed at `time` (for tests of RP-3 §8 silence).
    public mutating func handle(_ event: RPMIEvent, at time: TimeInterval) -> Step {
        var step = Step()
        if link != nil, !isEnded {
            silence.heard(event, at: time)
        }
        switch event {
        case .connected(let id, let up) where link == nil && !isEnded && (call == nil || id == call):
            silence = Silence(at: time)
            connect(up, step: &step)
        case .failed(let id, let failure) where link == nil && !isEnded && call != nil && id == call:
            ending = .callFailed(failure.code)
        case .received(let name, let data) where isMine(name):
            step.sessionEvents = engine.receive(data)
            send(transmissionsDue: &step)
        case .queued(let name, let bytes) where isMine(name):
            queued = bytes
        case .disconnected(let name, let reason, _) where isMine(name):
            link = nil
            ending = .disconnected(reason)
            step.sessionEvents = engine.linkLost()
        default:
            break
        }
        endOnSilence(at: time, step: &step)
        hangUpWhenDone(step: &step)
        return step
    }

    /// The program gives up (it was cancelled): ends the link now and tells the engine it broke.
    public mutating func abandon() -> Step {
        var step = Step()
        guard !isEnded else { return step }
        if let link {
            step.requests.append(.abort(link: link))
            step.sessionEvents = engine.linkLost()
            self.link = nil
            ending = .disconnected(.local)
        } else if call != nil {
            step.requests.append(.abort(link: nil))
            ending = .callFailed(.aborted)
        }
        return step
    }

    // MARK: - Steps

    private func isMine(_ name: String) -> Bool {
        link == name
    }

    private mutating func connect(_ up: RPMILink, step: inout Step) {
        link = up.link
        isCaller = up.direction == .outgoing
        do {
            if let opening = try engine.opening() {
                send(opening, step: &step)
            }
        } catch {
            ending = .engineFailed(String(describing: error))
            step.requests.append(.disconnect(link: up.link))
            link = nil
        }
    }

    private mutating func send(transmissionsDue step: inout Step) {
        while let bytes = engine.transmit() {
            send(bytes, step: &step)
        }
    }

    private mutating func send(_ bytes: Data, step: inout Step) {
        guard let link else { return }
        transmissions += 1
        let number = isCaller ? 2 * transmissions - 1 : 2 * transmissions
        queued += bytes.count
        step.requests.append(.send(link: link, data: bytes, ref: Self.reference(forTransmission: number)))
    }

    private mutating func hangUpWhenDone(step: inout Step) {
        guard isCaller, !hangingUp, queued == 0, engine.isOver, let link, !isEnded else { return }
        hangingUp = true
        step.requests.append(.disconnect(link: link))
    }

    /// RP-3 §8: either side ends a quiet link.
    private mutating func endOnSilence(at time: TimeInterval, step: inout Step) {
        guard !isEnded, let link, silence.isOver(quiet: quiet, at: time) else { return }
        step.requests.append(.disconnect(link: link))
        step.sessionEvents = engine.linkLost()
        self.link = nil
        ending = .silence
    }
}
