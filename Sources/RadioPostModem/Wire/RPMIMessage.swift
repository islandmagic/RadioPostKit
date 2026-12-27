// SPDX-License-Identifier: MIT OR Apache-2.0

/// An `id` or a `ref`: a string or an integer (RP-4 §2, §4). The adapter copies it unchanged.
public enum RPMIIdentifier: Sendable, Hashable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    case string(String)
    case integer(Int64)

    public init(stringLiteral value: String) {
        self = .string(value)
    }

    public init(integerLiteral value: Int64) {
        self = .integer(value)
    }

    /// The identifier a JSON value holds: a string or an integer, and nothing else; a boolean
    /// is not one (RP-4 §2).
    public init?(json: JSONValue) {
        switch json {
        case .string(let value): self = .string(value)
        case .int:
            guard let value = json.intValue else { return nil }
            self = .integer(Int64(value))
        default: return nil
        }
    }

    public var json: JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .integer(let value): .int(value)
        }
    }
}

/// One RPMI message: a JSON object (RP-4 §2). Messages compare as JSON values, never as text.
public struct RPMIMessage: Sendable, Hashable {
    public static let opMember = "op"
    public static let idMember = "id"

    public var members: [String: JSONValue]

    public init(members: [String: JSONValue]) {
        self.members = members
    }

    /// A message with `op`, then `id` when there is one, then more members.
    public init(op: String, id: RPMIIdentifier? = nil, _ more: [String: JSONValue] = [:]) {
        var members = more
        members[Self.opMember] = .string(op)
        if let id { members[Self.idMember] = id.json }
        self.members = members
    }

    public var op: String? {
        members[Self.opMember]?.stringValue
    }

    /// The `id`, when it is a string or an integer.
    public var id: RPMIIdentifier? {
        members[Self.idMember].flatMap(RPMIIdentifier.init(json:))
    }

    public subscript(member: String) -> JSONValue? {
        members[member]
    }

    public var json: JSONValue {
        .object(members)
    }
}

/// RP-4 §7's codes, and RP-0 §9.3's where one fits (`malformed`, `not-authorized`, `timeout`).
public struct RPMIErrorCode: RawRepresentable, Sendable, Hashable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String {
        rawValue
    }

    /// The request is not known, or the modem cannot do it.
    public static let unsupported: RPMIErrorCode = "unsupported"
    /// No RPMI version in common.
    public static let unsupportedVersion: RPMIErrorCode = "unsupported-version"
    /// The adapter cannot reach its modem.
    public static let noModem: RPMIErrorCode = "no-modem"
    /// No such link of this host's.
    public static let notConnected: RPMIErrorCode = "not-connected"
    /// The modem refused (a rule, a setting, the band, no callsigns yet).
    public static let refused: RPMIErrorCode = "refused"
    /// The modem is doing something else.
    public static let busy: RPMIErrorCode = "busy"
    /// Another program on a shared modem holds the callsign.
    public static let claimed: RPMIErrorCode = "claimed"
    /// The host's `abort` ended its call under way (in `failed`).
    public static let aborted: RPMIErrorCode = "aborted"
    /// RP-0 §9.3: a line or request that does not read as RP-4 §2 says.
    public static let malformed: RPMIErrorCode = "malformed"
    /// RP-0 §9.3: an `as` that is not one of the host's callsigns.
    public static let notAuthorized: RPMIErrorCode = "not-authorized"
    /// RP-4 §5 `failed`: no answer.
    public static let timeout: RPMIErrorCode = "timeout"
}
