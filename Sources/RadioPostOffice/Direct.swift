// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// This user's part in a station-to-station session (RP-5 §6.6).
public enum DirectRole: String, Sendable, Hashable {
    case caller
    case called
}

/// A message a session handed over or received, with its air form as it crossed (RP-5 §6.6).
public struct ReportedMessage: Sendable, Hashable {
    public var id: ContentID
    public var air: Data

    public init(id: ContentID, air: Data) {
        self.id = id
        self.air = air
    }

    /// The ID is the air form's own (RP-2 §3); `malformed` when the air form is not a message.
    public init(air: Data) throws {
        let canonical = try AirForm.canonicalEncoding(of: air)
        self.init(id: ContentID.of(canonicalEncoding: canonical), air: air)
    }

    var json: JSONValue {
        ["id": .string(id.text), "air": .string(JWS.base64URLEncode(air))]
    }
}

/// One station-to-station session, ready for `POST /direct` (RP-5 §6.6).
public struct DirectSessionReport: Sendable, Hashable {
    /// The station called's clock when the session started: its `WELCOME` `time`.
    public var started: UInt64
    public var role: DirectRole
    public var mine: SessionProof
    public var theirs: SessionProof
    /// The caller's `HELLO` nonce when `mine`'s statement is in challenge form (RP-5 §6.6).
    public var nonce: Data?
    /// The messages this user handed over and the other station listed `complete`.
    public var sent: [ReportedMessage]
    /// The messages this user received and listed `complete`.
    public var received: [ReportedMessage]

    /// `proofs` are what an engine keeps (`CallerEngine.proofs`, `CalledEngine.proofs`).
    public init(
        role: DirectRole,
        proofs: SessionProofs,
        sent: [ReportedMessage],
        received: [ReportedMessage],
        nonce: Data? = nil
    ) {
        self.started = proofs.started
        self.role = role
        self.mine = proofs.mine
        self.theirs = proofs.theirs
        self.nonce = nonce
        self.sent = sent
        self.received = received
    }

    /// From the session's events: `delivered` lists the IDs the other station holds, and the
    /// received messages carry the air form they arrived in (`SessionEvent.received`). `outgoing`
    /// is what this user offered.
    public init(
        role: DirectRole,
        proofs: SessionProofs,
        outgoing: [OutgoingMessage],
        events: [SessionEvent],
        nonce: Data? = nil
    ) {
        var delivered: Set<ContentID> = []
        var received: [ReportedMessage] = []
        for event in events {
            switch event {
            case .delivered(let id): delivered.insert(id)
            case .received(_, let message, let air): received.append(ReportedMessage(id: message.contentID, air: air))
            default: break
            }
        }
        self.init(
            role: role,
            proofs: proofs,
            sent: outgoing.filter { delivered.contains($0.id) }.map { ReportedMessage(id: $0.id, air: $0.air) },
            received: received,
            nonce: nonce
        )
    }

    var json: JSONValue {
        var members: [String: JSONValue] = [
            "started": .int(Int64(started)),
            "role": .string(role.rawValue),
            "mine": Self.json(of: mine),
            "theirs": Self.json(of: theirs),
            "sent": .array(sent.map(\.json)),
            "received": .array(received.map(\.json)),
        ]
        if let nonce { members["nonce"] = .string(JWS.base64URLEncode(nonce)) }
        return .object(members)
    }

    private static func json(of proof: SessionProof) -> JSONValue {
        [
            "statement": .string(JWS.base64URLEncode(proof.statement)),
            "signature": .string(JWS.base64URLEncode(proof.signature)),
            "credential": .string(JWS.base64URLEncode(proof.credential)),
        ]
    }
}

/// The post office's answer for one message of a reported session (RP-5 §6.6).
public struct DirectResult: Sendable, Hashable {
    public enum Status: Sendable, Hashable {
        /// Taken: as mail the user sent, or filed in the mailbox.
        case accepted
        /// The post office already had it.
        case duplicate
        /// Not taken: `not-authorized`, as in RP-5 §5.4.
        case refused(code: ErrorCode, name: String?)
    }

    public var id: ContentID
    public var status: Status
    /// The recipients a sent message was sent on to.
    public var sentOn: [String]?
    /// The serial a received message was filed under.
    public var serial: UInt64?

    init(_ value: JSONValue) throws {
        guard let text = value["id"]?.string, let id = ContentID(text: text),
              let status = value["status"]?.string
        else {
            throw OfficeError.malformedResponse("/direct: a result without id or status")
        }
        self.id = id
        self.sentOn = value["sent_on"]?.strings
        self.serial = value["serial"]?.uint
        switch status {
        case "accepted": self.status = .accepted
        case "duplicate": self.status = .duplicate
        case "refused":
            let name = value["name"]?.string
            guard let code = value["code"]?.uint.flatMap({ ErrorCode(rawValue: $0) }) ?? name.flatMap({ ErrorCode(name: $0) }) else {
                throw OfficeError.malformedResponse("/direct: a refusal without an error")
            }
            self.status = .refused(code: code, name: name)
        default:
            throw OfficeError.malformedResponse("/direct: unknown status")
        }
    }
}

/// What became of one reported session (RP-5 §6.6): a result per message, or the session's own
/// failure, in which case nothing of it was taken.
public enum DirectSessionOutcome: Sendable, Hashable {
    /// `sent` first, then `received`, each in the order given.
    case results([DirectResult])
    case refused(code: ErrorCode, name: String?)

    init(_ value: JSONValue) throws {
        if let results = value["results"]?.array {
            self = .results(try results.map(DirectResult.init))
            return
        }
        let name = value["name"]?.string
        guard let code = value["code"]?.uint.flatMap({ ErrorCode(rawValue: $0) }) ?? name.flatMap({ ErrorCode(name: $0) }) else {
            throw OfficeError.malformedResponse("/direct: a session with neither results nor an error")
        }
        self = .refused(code: code, name: name)
    }
}

extension OfficeSession {
    /// RP-5 §6.6: reports station-to-station sessions to this user's own post office, oldest first.
    /// Sending the same report again changes nothing: every message is a `duplicate`. Not for a
    /// gateway's token (`not-authorized`).
    public func reportDirect(_ sessions: [DirectSessionReport]) async throws -> [DirectSessionOutcome] {
        let path = "/direct"
        let answer = try await sendForObject("POST", path, body: [
            "sessions": .array(sessions.map(\.json)),
        ])
        guard let outcomes = answer["sessions"]?.array, outcomes.count == sessions.count else {
            throw OfficeError.malformedResponse("\(path): not one entry per session")
        }
        return try outcomes.map(DirectSessionOutcome.init)
    }
}
