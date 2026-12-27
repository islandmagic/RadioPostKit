// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Which station placed the call (RP-4 §5 `connected`).
public enum RPMIDirection: String, Sendable, Hashable {
    /// A call this host answered.
    case incoming = "in"
    /// A call this host placed.
    case outgoing = "out"
}

/// A link that is up (RP-4 §5 `connected`).
public struct RPMILink: Sendable, Hashable {
    /// The adapter's own name for the link.
    public var link: String
    /// The station at the other end.
    public var remote: String
    /// The host's callsign on this link.
    public var local: String
    public var direction: RPMIDirection
    /// The bandwidth in Hz, when the modem says.
    public var bandwidth: Int?

    public init(link: String, remote: String, local: String, direction: RPMIDirection, bandwidth: Int? = nil) {
        self.link = link
        self.remote = remote
        self.local = local
        self.direction = direction
        self.bandwidth = bandwidth
    }
}

/// One of the host's links in `status` (RP-4 §4).
public struct RPMILinkStatus: Sendable, Hashable {
    public var link: String
    public var remote: String
    public var direction: RPMIDirection
    /// Bytes still queued.
    public var queued: Int

    public init(link: String, remote: String, direction: RPMIDirection, queued: Int) {
        self.link = link
        self.remote = remote
        self.direction = direction
        self.queued = queued
    }
}

/// Why a link is gone (RP-4 §5 `disconnected`).
public struct RPMIDisconnectReason: RawRepresentable, Sendable, Hashable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    /// The host asked.
    public static let local: RPMIDisconnectReason = "local"
    /// The other station hung up.
    public static let remote: RPMIDisconnectReason = "remote"
    public static let timeout: RPMIDisconnectReason = "timeout"
    public static let failure: RPMIDisconnectReason = "failure"
}

/// What an adapter says (RP-4 §3 to §6).
public enum RPMIEvent: Sendable, Hashable {
    /// The answer to `hello`.
    case hello(id: RPMIIdentifier?, version: Int, modem: String, caps: RPMICaps)
    /// A request done.
    case ok(id: RPMIIdentifier)
    /// A request failed, or something went wrong.
    case error(id: RPMIIdentifier?, code: RPMIErrorCode, text: String?)
    /// A call to one of the host's callsigns is being answered.
    case incoming(remote: String, local: String)
    /// A call to one of the host's callsigns may be arriving, or (false) came to nothing.
    case arriving(Bool)
    /// A link is up. For a call the host placed it answers the `connect` and carries its `id`.
    case connected(id: RPMIIdentifier?, link: RPMILink)
    /// A call ended without a link: `timeout`, `refused`, `busy` or `aborted`.
    case failed(id: RPMIIdentifier?, RPMIFailure)
    /// Bytes arrived on a link, in order; they keep no `send` boundaries (§5).
    case received(link: String, data: Data)
    /// Bytes still queued on the link.
    case queued(link: String, bytes: Int)
    /// The other station holds every byte up to the end of the send with this `ref`.
    case delivered(link: String, ref: RPMIIdentifier)
    /// The link is gone.
    case disconnected(link: String, reason: RPMIDisconnectReason, text: String?)
    /// What the modem knows about the path.
    case quality(RPMIQuality)
    /// Whether the channel is in use by others.
    case busy(Bool)
    /// A station was heard (§4.4).
    case heard(RPMIHeard)
    /// The answer to `stations`: the stations heard, the most recently heard first (§4.4).
    case stations(id: RPMIIdentifier?, [RPMIHeard])
    /// A beacon of this host's has gone out, or will not (§4.4).
    case beaconSent(RPMIBeaconSent)
    /// The radio's dial: the answer to `dial`, or, with no `id`, a change of it.
    case dial(id: RPMIIdentifier?, dialHz: Int)
    /// A scan: the answer to `scan`, or, with no `id`, its dials changed or it ended (§4.2).
    case scan(id: RPMIIdentifier?, dials: [Int], scanSeconds: Int?, why: String?)
    /// A broadcast heard (§6).
    case broadcast(RPMIBroadcast)
    /// A broadcast of this host's has gone out, or will not.
    case broadcastSent(ref: RPMIIdentifier?, sent: Bool, text: String?)
    /// The answer to `status`.
    case status(id: RPMIIdentifier?, RPMIStatus)
    /// An `op` this kit does not know: a host ignores it (§2).
    case unknown(op: String)

    /// The `id` an answer carries, when it has one.
    public var id: RPMIIdentifier? {
        switch self {
        case .hello(let id, _, _, _), .error(let id, _, _), .connected(let id, _), .failed(let id, _),
             .dial(let id, _), .scan(let id, _, _, _), .stations(let id, _), .status(let id, _):
            id
        case .ok(let id):
            id
        default:
            nil
        }
    }
}

/// What is wrong with an adapter's message, for a host to log; it ignores the message (§2).
public struct RPMIEventProblem: Error, Sendable, Hashable {
    public let text: String
}

extension RPMIEvent {
    /// The event an adapter's message holds. An `op` RP-4 does not name is `.unknown`, and members
    /// it does not name are ignored (RP-4 §2). A known event that lacks a member it needs, or has
    /// one of the wrong type, is a problem.
    public init(message: RPMIMessage) throws(RPMIEventProblem) {
        let reader = EventReader(message: message)
        let id = message.id
        switch message.op ?? "" {
        case "hello":
            self = .hello(
                id: id, version: try reader.integer("version"), modem: try reader.text("modem"),
                caps: RPMICaps(json: message["caps"])
            )
        case "ok":
            guard let id else { throw RPMIEventProblem(text: "an `ok` with no `id`") }
            self = .ok(id: id)
        case "error":
            self = .error(id: id, code: RPMIErrorCode(rawValue: try reader.text("code")), text: reader.optionalText("text"))
        case "incoming":
            self = .incoming(remote: try reader.text("remote"), local: try reader.text("local"))
        case "arriving":
            self = .arriving(try reader.flag("on"))
        case "connected":
            self = .connected(id: id, link: try reader.link())
        case "failed":
            self = .failed(id: id, RPMIFailure(
                code: RPMIErrorCode(rawValue: try reader.text("code")), text: reader.optionalText("text"),
                heard: message["heard"]?.boolValue, snrDB: message["snr_db"]?.doubleValue
            ))
        case "received":
            self = .received(link: try reader.text("link"), data: try reader.data())
        case "queued":
            self = .queued(link: try reader.text("link"), bytes: try reader.integer("bytes"))
        case "delivered":
            self = .delivered(link: try reader.text("link"), ref: try reader.reference("ref"))
        case "disconnected":
            self = .disconnected(
                link: try reader.text("link"),
                reason: RPMIDisconnectReason(rawValue: try reader.text("reason")),
                text: reader.optionalText("text")
            )
        case "quality":
            self = .quality(RPMIQuality(
                link: reader.optionalText("link"), snrDB: message["snr_db"]?.doubleValue,
                rateBPS: message["rate_bps"]?.doubleValue, receiving: message["receiving"]?.boolValue,
                peerSNRDB: message["peer_snr_db"]?.doubleValue
            ))
        case "busy":
            self = .busy(try reader.flag("busy"))
        case "heard":
            self = .heard(try reader.heard())
        case "stations":
            self = .stations(id: id, try reader.stations())
        case "beacon-sent":
            self = .beaconSent(RPMIBeaconSent(
                ref: message["ref"].flatMap(RPMIIdentifier.init(json:)), sent: try reader.flag("sent"),
                dialHz: message["dial_hz"]?.intValue, text: reader.optionalText("text"),
                form: reader.optionalText("form"), widthHz: message["width_hz"]?.intValue
            ))
        case "dial":
            self = .dial(id: id, dialHz: try reader.integer("dial_hz"))
        case "scan":
            self = .scan(
                id: id, dials: try reader.integers("dials"), scanSeconds: message["scan_s"]?.intValue,
                why: reader.optionalText("why")
            )
        case "broadcast":
            self = .broadcast(RPMIBroadcast(
                source: try reader.text("source"), data: try reader.data(),
                snrDB: message["snr_db"]?.doubleValue, dialHz: message["dial_hz"]?.intValue
            ))
        case "broadcast-sent":
            self = .broadcastSent(
                ref: message["ref"].flatMap(RPMIIdentifier.init(json:)), sent: try reader.flag("sent"),
                text: reader.optionalText("text")
            )
        case "status":
            self = .status(id: id, RPMIStatus(
                listening: try reader.flag("listening"), callsigns: try reader.texts("callsigns"),
                busy: try reader.flag("busy"), links: try reader.linkStatuses(),
                dialHz: message["dial_hz"]?.intValue, answers: reader.optionalIntegers("answers"),
                scanning: reader.optionalIntegers("scanning"), beaconing: message["beaconing"]?.intValue
            ))
        case let other:
            self = .unknown(op: other)
        }
    }

    /// The event as a message, for an adapter to write.
    public var message: RPMIMessage {
        switch self {
        case .hello(let id, let version, let modem, let caps):
            RPMIMessage(op: "hello", id: id, ["version": .integer(version), "modem": .string(modem), "caps": caps.json])
        case .ok(let id):
            RPMIMessage(op: "ok", id: id)
        case .error(let id, let code, let text):
            RPMIMessage(op: "error", id: id, Self.members(["code": .string(code.rawValue), "text": text.map(JSONValue.string)]))
        case .incoming(let remote, let local):
            RPMIMessage(op: "incoming", ["remote": .string(remote), "local": .string(local)])
        case .connected(let id, let link):
            RPMIMessage(op: "connected", id: id, Self.members([
                "link": .string(link.link), "remote": .string(link.remote), "local": .string(link.local),
                "direction": .string(link.direction.rawValue), "bandwidth": link.bandwidth.map(JSONValue.integer),
            ]))
        case .arriving(let on):
            RPMIMessage(op: "arriving", ["on": .bool(on)])
        case .failed(let id, let failure):
            RPMIMessage(op: "failed", id: id, Self.members([
                "code": .string(failure.code.rawValue), "text": failure.text.map(JSONValue.string),
                "heard": failure.heard.map(JSONValue.bool), "snr_db": failure.snrDB.map(JSONValue.double),
            ]))
        case .received(let link, let data):
            RPMIMessage(op: "received", ["link": .string(link), "data": .string(RPMIWire.encodeData(data))])
        case .queued(let link, let bytes):
            RPMIMessage(op: "queued", ["link": .string(link), "bytes": .integer(bytes)])
        case .delivered(let link, let ref):
            RPMIMessage(op: "delivered", ["link": .string(link), "ref": ref.json])
        case .disconnected(let link, let reason, let text):
            RPMIMessage(op: "disconnected", Self.members([
                "link": .string(link), "reason": .string(reason.rawValue), "text": text.map(JSONValue.string),
            ]))
        case .quality(let quality):
            RPMIMessage(op: "quality", Self.members([
                "link": quality.link.map(JSONValue.string), "snr_db": quality.snrDB.map(JSONValue.double),
                "rate_bps": quality.rateBPS.map(JSONValue.double), "receiving": quality.receiving.map(JSONValue.bool),
                "peer_snr_db": quality.peerSNRDB.map(JSONValue.double),
            ]))
        case .busy(let busy):
            RPMIMessage(op: "busy", ["busy": .bool(busy)])
        case .heard(let heard):
            RPMIMessage(op: "heard", Self.members(of: heard))
        case .stations(let id, let stations):
            RPMIMessage(op: "stations", id: id, ["stations": .array(stations.map { .object(Self.members(of: $0)) })])
        case .beaconSent(let beacon):
            RPMIMessage(op: "beacon-sent", Self.members([
                "ref": beacon.ref?.json, "sent": .bool(beacon.sent), "dial_hz": beacon.dialHz.map(JSONValue.integer),
                "text": beacon.text.map(JSONValue.string), "form": beacon.form.map(JSONValue.string),
                "width_hz": beacon.widthHz.map(JSONValue.integer),
            ]))
        case .dial(let id, let dialHz):
            RPMIMessage(op: "dial", id: id, ["dial_hz": .integer(dialHz)])
        case .scan(let id, let dials, let scanSeconds, let why):
            RPMIMessage(op: "scan", id: id, Self.members([
                "dials": .integers(dials), "scan_s": scanSeconds.map(JSONValue.integer), "why": why.map(JSONValue.string),
            ]))
        case .broadcast(let heard):
            RPMIMessage(op: "broadcast", Self.members([
                "source": .string(heard.source), "data": .string(RPMIWire.encodeData(heard.data)),
                "snr_db": heard.snrDB.map(JSONValue.double), "dial_hz": heard.dialHz.map(JSONValue.integer),
            ]))
        case .broadcastSent(let ref, let sent, let text):
            RPMIMessage(op: "broadcast-sent", Self.members([
                "ref": ref?.json, "sent": .bool(sent), "text": text.map(JSONValue.string),
            ]))
        case .status(let id, let status):
            RPMIMessage(op: "status", id: id, Self.members([
                "listening": .bool(status.listening), "callsigns": .strings(status.callsigns),
                "busy": .bool(status.busy), "dial_hz": status.dialHz.map(JSONValue.integer),
                "answers": status.answers.map(JSONValue.integers), "scanning": status.scanning.map(JSONValue.integers),
                "beaconing": status.beaconing.map(JSONValue.integer),
                "links": .array(status.links.map { link in
                    .object([
                        "link": .string(link.link), "remote": .string(link.remote),
                        "direction": .string(link.direction.rawValue), "queued": .integer(link.queued),
                    ])
                }),
            ]))
        case .unknown(let op):
            RPMIMessage(op: op)
        }
    }

    /// The members that are present: a nil member is left out.
    private static func members(_ optional: [String: JSONValue?]) -> [String: JSONValue] {
        optional.compactMapValues { $0 }
    }

    /// A station heard, in its own event and in `stations` alike (RP-4 §4.4).
    private static func members(of heard: RPMIHeard) -> [String: JSONValue] {
        members([
            "callsign": .string(heard.callsign), "snr_db": heard.snrDB.map(JSONValue.double),
            "bandwidth": heard.bandwidth.map(JSONValue.integer), "kind": (heard.kind?.rawValue).map(JSONValue.string),
            "to": heard.to.map(JSONValue.string), "answers": heard.answers.map(JSONValue.bool),
            "dial_hz": heard.dialHz.map(JSONValue.integer), "position": heard.position?.json,
            "at": heard.at.map(JSONValue.integer), "form": heard.form.map(JSONValue.string),
            "width_hz": heard.widthHz.map(JSONValue.integer),
        ])
    }
}

/// Reads an adapter's message member by member.
private struct EventReader {
    let message: RPMIMessage

    func problem(_ text: String) -> RPMIEventProblem {
        RPMIEventProblem(text: text)
    }

    func text(_ name: String) throws(RPMIEventProblem) -> String {
        guard let value = message[name]?.stringValue else { throw problem("no `\(name)` string") }
        return value
    }

    func optionalText(_ name: String) -> String? {
        message[name]?.stringValue
    }

    func integer(_ name: String) throws(RPMIEventProblem) -> Int {
        guard let value = message[name]?.intValue else { throw problem("no `\(name)` integer") }
        return value
    }

    func integers(_ name: String) throws(RPMIEventProblem) -> [Int] {
        guard let items = message[name]?.arrayValue else { throw problem("no `\(name)` list") }
        let values = items.compactMap(\.intValue)
        guard values.count == items.count else { throw problem("`\(name)` is not a list of integers") }
        return values
    }

    /// A list of integers, or nil when it is absent or is not one: a host ignores what it cannot read.
    func optionalIntegers(_ name: String) -> [Int]? {
        try? integers(name)
    }

    /// A station heard. A position this kit cannot read is left out.
    func heard() throws(RPMIEventProblem) -> RPMIHeard {
        RPMIHeard(
            callsign: try text("callsign"), snrDB: message["snr_db"]?.doubleValue,
            bandwidth: message["bandwidth"]?.intValue,
            kind: optionalText("kind").map(RPMIHeard.Kind.init(rawValue:)), to: optionalText("to"),
            answers: message["answers"]?.boolValue, dialHz: message["dial_hz"]?.intValue,
            position: message["position"].flatMap(RPMIPosition.init(json:)), at: message["at"]?.intValue,
            form: optionalText("form"), widthHz: message["width_hz"]?.intValue
        )
    }

    /// The entries of `stations`; one without a callsign is left out, so that it does not cost the
    /// host the others.
    func stations() throws(RPMIEventProblem) -> [RPMIHeard] {
        guard let items = message["stations"]?.arrayValue else { throw problem("no `stations` list") }
        return items.compactMap { item in
            item.objectValue.flatMap { try? EventReader(message: RPMIMessage(members: $0)).heard() }
        }
    }

    func texts(_ name: String) throws(RPMIEventProblem) -> [String] {
        guard let items = message[name]?.arrayValue else { throw problem("no `\(name)` list") }
        return items.compactMap(\.stringValue)
    }

    func flag(_ name: String) throws(RPMIEventProblem) -> Bool {
        guard let value = message[name]?.boolValue else { throw problem("no `\(name)` true or false") }
        return value
    }

    func reference(_ name: String) throws(RPMIEventProblem) -> RPMIIdentifier {
        guard let value = message[name].flatMap(RPMIIdentifier.init(json:)) else { throw problem("no `\(name)`") }
        return value
    }

    func data() throws(RPMIEventProblem) -> Data {
        guard let text = message["data"], let data = RPMIWire.decodeData(text) else {
            throw problem("no `data` in standard base64")
        }
        return data
    }

    func direction(of members: RPMIMessage) throws(RPMIEventProblem) -> RPMIDirection {
        guard let direction = members["direction"]?.stringValue.flatMap(RPMIDirection.init(rawValue:)) else {
            throw problem("`direction` is neither `in` nor `out`")
        }
        return direction
    }

    func link() throws(RPMIEventProblem) -> RPMILink {
        RPMILink(
            link: try text("link"), remote: try text("remote"), local: try text("local"),
            direction: try direction(of: message), bandwidth: message["bandwidth"]?.intValue
        )
    }

    func linkStatuses() throws(RPMIEventProblem) -> [RPMILinkStatus] {
        guard let items = message["links"]?.arrayValue else { throw problem("no `links`") }
        return try items.map { item throws(RPMIEventProblem) in
            guard let members = item.objectValue else { throw problem("a link that is not an object") }
            let entry = EventReader(message: RPMIMessage(members: members))
            return RPMILinkStatus(
                link: try entry.text("link"), remote: try entry.text("remote"),
                direction: try entry.direction(of: entry.message), queued: members["queued"]?.intValue ?? 0
            )
        }
    }
}
