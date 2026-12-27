// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// What a gateway last reported to its post office (RP-5 §5.9), as the status list keeps it.
public struct GatewayReport: Sendable, Hashable {
    /// What the gateway is doing.
    public enum State: String, Sendable, Hashable {
        /// It answers calls on each channel it reports up.
        case listening
        /// It is carrying a session: a call now waits until that ends.
        case session
        /// It is starting, or reaching its modem again, and answers no call yet.
        case opening
        /// It answers no call.
        case stopped
    }

    /// A channel of the gateway's record, and whether it listens there now.
    public struct Channel: Sendable, Hashable {
        public var dialHz: UInt64
        public var modem: String
        public var isUp: Bool

        init?(_ value: JSONValue) {
            guard let dialHz = value["dial_hz"]?.uint, let modem = value["modem"]?.string,
                  let isUp = value["up"]?.bool
            else {
                return nil
            }
            self.dialHz = dialHz
            self.modem = modem
            self.isUp = isUp
        }
    }

    public var state: State
    public var channels: [Channel]
    /// Names from RP-0 §9.7. One the reader does not know is a problem all the same, shown by its name.
    public var problems: [String]
    /// The hour in which its last session ended.
    public var carried: UInt64?

    /// `nil` for a state this kit does not know: such a report says nothing (RP-5 §4.6).
    init?(_ value: JSONValue) {
        guard let state = value["state"]?.string.flatMap(State.init(rawValue:)) else { return nil }
        self.state = state
        self.channels = (value["channels"]?.array ?? []).compactMap(Channel.init)
        self.problems = (value["problems"]?.array ?? []).compactMap(\.string)
        self.carried = value["carried"]?.uint
    }

    /// Whether it listens on a channel of its record; `nil` when the report does not name it, which
    /// says nothing either way.
    public func isUp(dialHz: UInt64, modem: String) -> Bool? {
        channels.first { $0.dialHz == dialHz && $0.modem == modem }?.isUp
    }

    /// Listening, with a channel down or with any problem (RP-5 §4.6).
    public var isPartlyWorking: Bool {
        state == .listening && (!problems.isEmpty || channels.contains { !$0.isUp })
    }
}

/// One entry of `GET /gateways/status` (RP-5 §4.6).
public struct GatewayStatus: Sendable, Hashable {
    /// A report counts for this long, in seconds: after that it says what the gateway last said, not
    /// what it does now.
    public static let currentFor: UInt64 = 15 * 60

    public var callsign: String
    /// When it last reached its post office, to the minute.
    public var seen: UInt64?
    /// When its last report came, by the post office's clock.
    public var reported: UInt64
    /// The last report, however old; `nil` when it says nothing this kit can read.
    public var lastReport: GatewayReport?

    init?(_ value: JSONValue) {
        guard let callsign = value["callsign"]?.string, let reported = value["reported"]?.uint else { return nil }
        self.callsign = callsign
        self.seen = value["seen"]?.uint
        self.reported = reported
        self.lastReport = value["report"].flatMap(GatewayReport.init)
    }

    /// Whether the report is within 15 minutes of the reader's clock, either way.
    public func isCurrent(at now: UInt64) -> Bool {
        max(now, reported) - min(now, reported) <= Self.currentFor
    }

    /// What the gateway does now; `nil` when its report is old or says nothing.
    public func report(at now: UInt64) -> GatewayReport? {
        isCurrent(at: now) ? lastReport : nil
    }
}

/// `GET /gateways/status` (RP-5 §4.6): the gateways of one post office that report.
public struct GatewayStatusList: Sendable, Hashable {
    public var issued: UInt64
    /// By callsign, as the gateway's record gives it.
    public var statuses: [String: GatewayStatus]

    /// Reads a verified payload. An entry whose callsign `gateways`, the same post office's list,
    /// does not name is ignored.
    public init(_ value: JSONValue, listed gateways: [GatewayRecord]) throws {
        guard let issued = value["issued"]?.uint, let entries = value["status"]?.array else {
            throw OfficeError.document(.malformed)
        }
        let named = Set(gateways.map(\.callsign))
        self.issued = issued
        self.statuses = Dictionary(
            entries.compactMap(GatewayStatus.init).filter { named.contains($0.callsign) }.map { ($0.callsign, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

extension OfficeClient {
    public static let gatewayStatusPath = "/gateways/status"

    /// RP-5 §4.6: whether this post office's gateways are on the air, checked with the keys its list
    /// is checked with; `nil` when it does not offer the status list. Ask the post office whose list
    /// gave the record, and no more than once a minute.
    public func gatewayStatus(
        acceptedKeys: [String: Data],
        listed gateways: [GatewayRecord]
    ) async throws -> GatewayStatusList? {
        let jws: String
        do {
            jws = try await fetchSigned(Self.gatewayStatusPath)
        } catch OfficeError.problem(let problem) where problem.status == 404 {
            return nil
        }
        return try GatewayStatusList(SignedDocument.payload(of: jws, keys: acceptedKeys), listed: gateways)
    }
}
