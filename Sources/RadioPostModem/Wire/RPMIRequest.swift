// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The requests of RP-4 §4, read member by member.
public enum RPMIRequest: Sendable, Hashable {
    /// §3: the versions the host speaks, lowest and highest, and its name.
    case hello(lowest: Int, highest: Int, app: String)
    /// The callsigns this host answers to and calls as; the first is the default.
    case callsigns([String])
    /// Whether calls to this host's callsigns are answered.
    case listen(Bool)
    /// A call. `callSeconds` is `call_s`: how long the call's tries keep starting (§4). `via` names
    /// the digipeaters it goes through, in order; none is a direct call.
    case connect(remote: String, as: String?, bandwidth: Int?, callSeconds: Int?, via: [String] = [])
    /// Bytes to queue on a link; with a `ref`, the adapter later reports `delivered`.
    case send(link: String, data: Data, ref: RPMIIdentifier?)
    /// Close a link in order: what is queued goes first.
    case disconnect(link: String)
    /// End a link, or with none the call under way, now.
    case abort(link: String?)
    /// A frame to everyone listening (§6). A scan that has the dial `dialHz` goes there to send it.
    case broadcast(data: Data, ref: RPMIIdentifier?, dialHz: Int? = nil)
    case status
    /// The radio's dial (§4.1).
    case dial
    /// Set the radio's dial, in hertz (§4.1).
    case tune(dialHz: Int)
    /// Listen on each dial in turn, the first the home; none stops the host's scan (§4.2), and with
    /// `stay` leaves the radio where it is.
    case scan(dials: [Int], stay: Bool = false)
    /// A steady tone for an antenna tuner, 1 to `RPMIRequest.longestToneSeconds`; 0 stops one (§4.3).
    case tone(seconds: Int)
    /// The stations the modem has heard (§4.4).
    case stations
    /// One beacon (§4.4).
    case beacon(RPMIBeacon)

    /// The longest tuner tone a host may ask for, in seconds (RP-4 §4.3).
    public static let longestToneSeconds = 10

    /// The `op` that names the request.
    public var op: String {
        switch self {
        case .hello: "hello"
        case .callsigns: "callsigns"
        case .listen: "listen"
        case .connect: "connect"
        case .send: "send"
        case .disconnect: "disconnect"
        case .abort: "abort"
        case .broadcast: "broadcast"
        case .status: "status"
        case .dial: "dial"
        case .tune: "tune"
        case .scan: "scan"
        case .tone: "tone"
        case .stations: "stations"
        case .beacon: "beacon"
        }
    }

    /// Whether the request needs an `id` (§4: a `connect` and a `scan` do, the answers' `connected`
    /// and `scan` carry it) and a host gives one to every request but `send`, whose answers are
    /// events (`queued`, `delivered`).
    public var takesID: Bool {
        if case .send = self { false } else { true }
    }
}

/// A request and its `id`, as one line carries them.
public struct RPMIRequestMessage: Sendable, Hashable {
    public var id: RPMIIdentifier?
    public var request: RPMIRequest

    public init(id: RPMIIdentifier?, request: RPMIRequest) {
        self.id = id
        self.request = request
    }
}

/// What is wrong with a request that is a known `op`: the `text` of the `malformed` that answers it.
public struct RPMIMemberProblem: Error, Sendable, Hashable {
    public let text: String
}

extension RPMIRequestMessage {
    /// The request a message holds: nil for an `op` RP-4 §4 does not name (`unsupported`), and
    /// a thrown problem for a member the request needs that is missing or of the wrong type
    /// (`malformed`, RP-4 §2). Members not named are ignored.
    public init?(message: RPMIMessage) throws(RPMIMemberProblem) {
        guard let op = message.op else { return nil }
        guard let request = try RPMIRequest.read(op: op, from: message) else { return nil }
        self.init(id: message.id, request: request)
    }

    public var message: RPMIMessage {
        request.members(id: id)
    }
}

extension RPMIRequest {
    private static func problem(_ text: String) -> RPMIMemberProblem {
        RPMIMemberProblem(text: text)
    }

    private static func required(_ name: String, in message: RPMIMessage) throws(RPMIMemberProblem) -> JSONValue {
        guard let value = message[name] else { throw problem("no `\(name)`") }
        return value
    }

    private static func text(_ name: String, in message: RPMIMessage) throws(RPMIMemberProblem) -> String {
        guard let value = try required(name, in: message).stringValue else {
            throw problem("`\(name)` is not of its type")
        }
        return value
    }

    private static func optionalText(_ name: String, in message: RPMIMessage) throws(RPMIMemberProblem) -> String? {
        message[name] == nil ? nil : try text(name, in: message)
    }

    private static func integer(
        _ name: String, in message: RPMIMessage, where allowed: (Int) -> Bool = { _ in true }
    ) throws(RPMIMemberProblem) -> Int {
        guard let value = try required(name, in: message).intValue, allowed(value) else {
            throw problem("`\(name)` is not of its type")
        }
        return value
    }

    private static func optionalInteger(
        _ name: String, in message: RPMIMessage, where allowed: (Int) -> Bool = { _ in true }
    ) throws(RPMIMemberProblem) -> Int? {
        message[name] == nil ? nil : try integer(name, in: message, where: allowed)
    }

    private static func reference(in message: RPMIMessage) throws(RPMIMemberProblem) -> RPMIIdentifier? {
        guard let value = message["ref"] else { return nil }
        guard let reference = RPMIIdentifier(json: value) else { throw problem("`ref` is not of its type") }
        return reference
    }

    private static func data(in message: RPMIMessage) throws(RPMIMemberProblem) -> Data {
        guard let decoded = RPMIWire.decodeData(try required("data", in: message)) else {
            throw problem("`data` is not standard base64 with padding")
        }
        return decoded
    }

    private static func optionalFlag(_ name: String, in message: RPMIMessage) throws(RPMIMemberProblem) -> Bool? {
        guard let value = message[name] else { return nil }
        guard let flag = value.boolValue else { throw problem("`\(name)` is not of its type") }
        return flag
    }

    /// The members of `beacon` (RP-4 §4.4).
    private static func beacon(in message: RPMIMessage) throws(RPMIMemberProblem) -> RPMIBeacon {
        let position = message["position"].flatMap(RPMIPosition.init(json:))
        guard message["position"] == nil || position != nil else {
            throw problem("`position` is not of its type")
        }
        return RPMIBeacon(
            as: try optionalText("as", in: message),
            ref: try reference(in: message),
            withinSeconds: try optionalInteger("within_s", in: message) { RPMIBeacon.waits.contains($0) },
            dialHz: try optionalInteger("dial_hz", in: message) { $0 > 0 },
            position: position,
            modemPosition: try optionalFlag("modem_position", in: message)
        )
    }

    private static func textList(_ name: String, in message: RPMIMessage) throws(RPMIMemberProblem) -> [String] {
        guard let items = try required(name, in: message).arrayValue else { throw problem("`\(name)` is not of its type") }
        return try items.map { item throws(RPMIMemberProblem) in
            guard let text = item.stringValue else { throw problem("`\(name)` is not of its type") }
            return text
        }
    }

    private static func requireID(in message: RPMIMessage) throws(RPMIMemberProblem) {
        _ = try required(RPMIMessage.idMember, in: message)
    }

    /// RP-4 §4's members, in each request's own order, those without a `?` needed.
    static func read(op: String, from message: RPMIMessage) throws(RPMIMemberProblem) -> RPMIRequest? {
        switch op {
        case "hello":
            let version = try required("version", in: message).arrayValue
            guard let pair = version, pair.count == 2, let low = pair[0].intValue, let high = pair[1].intValue else {
                throw problem("`version` is not of its type")
            }
            return .hello(lowest: low, highest: high, app: try text("app", in: message))
        case "callsigns":
            return .callsigns(try textList("callsigns", in: message))
        case "listen":
            guard let on = try required("on", in: message).boolValue else { throw problem("`on` is not of its type") }
            return .listen(on)
        case "connect":
            try requireID(in: message)
            return .connect(
                remote: try text("remote", in: message),
                as: try optionalText("as", in: message),
                bandwidth: try optionalInteger("bandwidth", in: message),
                callSeconds: try optionalInteger("call_s", in: message) { $0 >= 0 },
                via: message["via"] == nil ? [] : try textList("via", in: message)
            )
        case "send":
            return .send(
                link: try text("link", in: message),
                data: try data(in: message),
                ref: try reference(in: message)
            )
        case "disconnect":
            return .disconnect(link: try text("link", in: message))
        case "abort":
            return .abort(link: try optionalText("link", in: message))
        case "broadcast":
            return .broadcast(
                data: try data(in: message), ref: try reference(in: message),
                dialHz: try optionalInteger("dial_hz", in: message) { $0 > 0 }
            )
        case "status":
            return .status
        case "dial":
            return .dial
        case "tune":
            return .tune(dialHz: try integer("dial_hz", in: message) { $0 > 0 })
        case "scan":
            try requireID(in: message)
            guard let items = try required("dials", in: message).arrayValue else {
                throw problem("`dials` is not of its type")
            }
            let dials = items.compactMap { $0.intValue.flatMap { $0 > 0 ? $0 : nil } }
            guard dials.count == items.count else { throw problem("`dials` is not of its type") }
            return .scan(dials: dials, stay: try optionalFlag("stay", in: message) ?? false)
        case "tone":
            return .tone(seconds: try integer("seconds", in: message) { (0...longestToneSeconds).contains($0) })
        case "stations":
            return .stations
        case "beacon":
            return .beacon(try beacon(in: message))
        default:
            return nil
        }
    }

    /// The request as a message with this `id`; a `nil` `id` writes none.
    func members(id: RPMIIdentifier?) -> RPMIMessage {
        var members: [String: JSONValue] = [:]
        switch self {
        case .hello(let lowest, let highest, let app):
            members["version"] = .integers([lowest, highest])
            members["app"] = .string(app)
        case .callsigns(let callsigns):
            members["callsigns"] = .strings(callsigns)
        case .listen(let on):
            members["on"] = .bool(on)
        case .connect(let remote, let local, let bandwidth, let callSeconds, let via):
            members["remote"] = .string(remote)
            members["as"] = local.map(JSONValue.string)
            members["bandwidth"] = bandwidth.map(JSONValue.integer)
            members["call_s"] = callSeconds.map(JSONValue.integer)
            if !via.isEmpty { members["via"] = .strings(via) }
        case .send(let link, let data, let ref):
            members["link"] = .string(link)
            members["data"] = .string(RPMIWire.encodeData(data))
            members["ref"] = ref?.json
        case .disconnect(let link):
            members["link"] = .string(link)
        case .abort(let link):
            members["link"] = link.map(JSONValue.string)
        case .broadcast(let data, let ref, let dialHz):
            members["data"] = .string(RPMIWire.encodeData(data))
            members["ref"] = ref?.json
            members["dial_hz"] = dialHz.map(JSONValue.integer)
        case .status, .dial, .stations:
            break
        case .tune(let dialHz):
            members["dial_hz"] = .integer(dialHz)
        case .scan(let dials, let stay):
            members["dials"] = .integers(dials)
            if stay { members["stay"] = .bool(true) }
        case .tone(let seconds):
            members["seconds"] = .integer(seconds)
        case .beacon(let beacon):
            members["as"] = beacon.callsign.map(JSONValue.string)
            members["ref"] = beacon.ref?.json
            members["within_s"] = beacon.withinSeconds.map(JSONValue.integer)
            members["dial_hz"] = beacon.dialHz.map(JSONValue.integer)
            members["position"] = beacon.position?.json
            members["modem_position"] = beacon.modemPosition.map(JSONValue.bool)
        }
        return RPMIMessage(op: op, id: id, members)
    }
}
