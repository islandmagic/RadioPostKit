// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-3 §5.1: the protocol version this kit speaks.
public enum SessionVersion {
    public static let current: UInt64 = 1
}

/// RP-3 §5.1: an offer, `[id, size, priority]`: a message the caller wants to send.
public struct Offer: Sendable, Hashable {
    public var id: ContentID
    /// The air form's size in bytes.
    public var size: UInt64
    /// RP-2 §2 priority.
    public var priority: UInt64

    public init(id: ContentID, size: UInt64, priority: UInt64) {
        self.id = id
        self.size = size
        self.priority = priority
    }

    var cbor: CBORValue {
        [.bytes(id.bytes), .unsigned(size), .unsigned(priority)]
    }

    init?(cbor value: CBORValue) {
        guard let items = value.arrayValue, items.count == 3,
              let id = items[0].dataValue.flatMap({ ContentID(bytes: $0) }),
              let size = items[1].uint,
              let priority = items[2].uint
        else { return nil }
        self.init(id: id, size: size, priority: priority)
    }
}

/// An `[id, offset]` pair: `HELLO` `partials`, `WELCOME` `accept` and `RECEIPT` `partial` (RP-3 §5.1, §5.2, §5.5).
public struct PartialReference: Sendable, Hashable {
    public var id: ContentID
    /// How many bytes of the air form are held.
    public var offset: UInt64

    public init(id: ContentID, offset: UInt64) {
        self.id = id
        self.offset = offset
    }

    var cbor: CBORValue {
        [.bytes(id.bytes), .unsigned(offset)]
    }
}

/// An `[id, code]` pair: `WELCOME` `decline` and `RECEIPT` `failed` (RP-3 §5.2, §5.5).
public struct Decline: Sendable, Hashable {
    public var id: ContentID
    public var code: ErrorCode

    public init(id: ContentID, code: ErrorCode) {
        self.id = id
        self.code = code
    }

    var cbor: CBORValue {
        [.bytes(id.bytes), .unsigned(code.rawValue)]
    }
}

/// An `[serial, ref]` pair: a held attachment asked for in `REQUEST` `files` (RP-3 §5.6).
public struct HeldFileRequest: Sendable, Hashable {
    public var serial: UInt64
    public var ref: Data

    public init(serial: UInt64, ref: Data) {
        self.serial = serial
        self.ref = ref
    }

    var cbor: CBORValue {
        [.unsigned(serial), .bytes(ref)]
    }
}

/// RP-3 §5.1: capabilities, in `HELLO` and `WELCOME`.
public struct Caps: Sendable, Hashable {
    /// RP-3 §2, §5.1: no station sends or asks for less.
    public static let minimumMaxPDU: UInt64 = 1024
    /// RP-2 §4: compressions 0 and 1 are always accepted.
    public static let defaultCompression: [UInt64] = [0, 1]

    /// Air-form compressions accepted (RP-2 §4).
    public var compression: [UInt64]
    /// The largest PDU accepted; at least 1 024.
    public var maxPDU: UInt64
    /// The caller would like a new credential (RP-3 §5.8).
    public var renew: Bool

    private enum Key {
        static let compression: UInt64 = 1
        static let maxPDU: UInt64 = 2
        static let renew: UInt64 = 3
    }

    public init(compression: [UInt64] = Caps.defaultCompression, maxPDU: UInt64 = Caps.minimumMaxPDU, renew: Bool = false) {
        self.compression = compression
        self.maxPDU = max(maxPDU, Self.minimumMaxPDU)
        self.renew = renew
    }

    /// Caps from a map, with RP-3's defaults for what is missing (§2, §5.1).
    init(cbor value: CBORValue?) {
        let compression = value?[Key.compression]?.arrayValue?.compactMap(\.uint)
        self.init(
            compression: compression ?? Self.defaultCompression,
            maxPDU: value?[Key.maxPDU]?.uint ?? Self.minimumMaxPDU,
            renew: value?[Key.renew]?.boolValue == true
        )
    }

    var cbor: CBORValue {
        var map: [CBORValue: CBORValue] = [
            .unsigned(Key.compression): .array(compression.map { .unsigned($0) }),
            .unsigned(Key.maxPDU): .unsigned(maxPDU),
        ]
        if renew {
            map[.unsigned(Key.renew)] = .bool(true)
        }
        return .map(map)
    }
}

/// RP-3 §5.2: the flags of a waiting entry.
public struct WaitingFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    /// Attachments held at the post office.
    public static let held = WaitingFlags(rawValue: 1)
    /// A copy placed ahead, served while offline.
    public static let copy = WaitingFlags(rawValue: 2)
    /// Handed between two users of a cut-off gateway (RP-7 §4.4).
    public static let local = WaitingFlags(rawValue: 4)
    /// Its sender is not shown to be licensed (RP-6 §5.1).
    public static let thirdParty = WaitingFlags(rawValue: 8)
}

/// RP-3 §5.2: a waiting entry, `[serial, id, from, subject, size, priority, flags]`.
public struct WaitingEntry: Sendable, Hashable {
    /// RP-3 §5.2: a subject is cut to this many bytes of UTF-8.
    public static let subjectByteLimit = 40

    /// The mailbox serial; 0 for a local message.
    public var serial: UInt64
    public var id: ContentID
    public var from: String
    public var subject: String
    /// The air form's size in bytes.
    public var size: UInt64
    public var priority: UInt64
    public var flags: WaitingFlags

    public init(
        serial: UInt64,
        id: ContentID,
        from: String,
        subject: String,
        size: UInt64,
        priority: UInt64,
        flags: WaitingFlags
    ) {
        self.serial = serial
        self.id = id
        self.from = from
        self.subject = subject
        self.size = size
        self.priority = priority
        self.flags = flags
    }

    /// The entry for a message to send, with its serial and flags.
    public init(serial: UInt64, outgoing: OutgoingMessage, flags: WaitingFlags = []) {
        self.init(
            serial: serial,
            id: outgoing.id,
            from: outgoing.message.from,
            subject: Self.cutSubject(outgoing.message.subject),
            size: UInt64(outgoing.air.count),
            priority: outgoing.priority,
            flags: flags
        )
    }

    var cbor: CBORValue {
        [
            .unsigned(serial), .bytes(id.bytes), .text(from), .text(subject),
            .unsigned(size), .unsigned(priority), .unsigned(flags.rawValue),
        ]
    }

    init?(cbor value: CBORValue) {
        guard let items = value.arrayValue, items.count == 7,
              let serial = items[0].uint,
              let id = items[1].dataValue.flatMap({ ContentID(bytes: $0) }),
              let from = items[2].stringValue,
              let subject = items[3].stringValue,
              let size = items[4].uint,
              let priority = items[5].uint,
              let flags = items[6].uint
        else { return nil }
        self.init(
            serial: serial, id: id, from: from, subject: subject,
            size: size, priority: priority, flags: WaitingFlags(rawValue: flags)
        )
    }

    /// A subject cut to at most 40 bytes of UTF-8, on a Unicode scalar boundary (RP-3 §5.2).
    public static func cutSubject(_ subject: String) -> String {
        var result = String.UnicodeScalarView()
        var byteCount = 0
        for scalar in subject.unicodeScalars {
            let width = String(scalar).utf8.count
            guard byteCount + width <= subjectByteLimit else { break }
            result.append(scalar)
            byteCount += width
        }
        return String(result)
    }
}

/// A message a station will send, with the air form it keeps for it: pieces resume only from the
/// same bytes (RP-3 §7).
public struct OutgoingMessage: Sendable, Hashable {
    public let message: Message
    /// The air form, made once.
    public let air: Data
    public let id: ContentID

    public init(message: Message, compression: AirForm.Compression = .none) {
        self.message = message
        self.air = AirForm.encode(canonicalEncoding: message.canonicalEncoding, compression: compression)
        self.id = message.contentID
    }

    /// RP-2 §2 priority: 0 routine, 1 priority, 2 emergency.
    public var priority: UInt64 {
        message.priority ?? Message.Priority.routine
    }

    /// The offer `HELLO` carries (RP-3 §5.1).
    public var offer: Offer {
        Offer(id: id, size: UInt64(air.count), priority: priority)
    }
}

extension Message {
    /// The addresses the message is for: `to` and `cc` (RP-2 §2).
    public var recipients: [String] {
        to + (cc ?? [])
    }

    /// Whether this message is addressed (`to` or `cc`) to `account` (RP-0 §6.2, RP-3 §10).
    public func isAddressed(to account: String) -> Bool {
        Address.among(account, in: recipients)
    }
}

/// A message received in part (RP-3 §7): the bytes held, and its serial if it had one.
public struct Partial: Sendable, Hashable {
    public var id: ContentID
    /// The air form's bytes held, from the start.
    public var held: Data
    /// The air form's whole length.
    public var total: UInt64
    /// The serial its `MSG` carried.
    public var serial: UInt64?

    public init(id: ContentID, held: Data, total: UInt64, serial: UInt64? = nil) {
        self.id = id
        self.held = Data(held)
        self.total = total
        self.serial = serial
    }

    var reference: PartialReference {
        PartialReference(id: id, offset: UInt64(held.count))
    }
}

/// One station's proof (RP-1 §6.4): its statement, the signature over it, and its credential.
public struct SessionProof: Sendable, Hashable {
    /// The statement as RP-1 §6.1 encodes it.
    public var statement: Data
    public var signature: Data
    public var credential: Data

    public init(statement: Data, signature: Data, credential: Data) {
        self.statement = statement
        self.signature = signature
        self.credential = credential
    }
}

/// What a station-to-station session leaves for its report (RP-5 §6.6): when it started, by the
/// station called's clock, and both stations' proofs. When the station called asked for a
/// challenge, `mine` is the challenge-form statement and `nonce` is the caller's `HELLO` nonce
/// (RP-1 §6.4).
public struct SessionProofs: Sendable, Hashable {
    public var started: UInt64
    public var mine: SessionProof
    public var theirs: SessionProof
    /// The caller's `HELLO` nonce when `mine` is in challenge form (RP-5 §6.6).
    public var nonce: Data?

    public init(started: UInt64, mine: SessionProof, theirs: SessionProof, nonce: Data? = nil) {
        self.started = started
        self.mine = mine
        self.theirs = theirs
        self.nonce = nonce.map { Data($0) }
    }
}

/// The post office keys and revocations a station checks the other station with (RP-1 §5).
public struct StationTrust: Sendable {
    public var postOffices: PostOfficeKeyStore
    public var revocations: RevocationStore

    public init(postOffices: PostOfficeKeyStore, revocations: RevocationStore = RevocationStore()) {
        self.postOffices = postOffices
        self.revocations = revocations
    }
}

/// What an engine tells the program driving it.
public enum SessionEvent: Sendable, Hashable {
    /// The station called is ready (`WELCOME` `status` `ready`), before anything else it said.
    /// `online`: the gateway reaches the caller's post office now. A message a cut-off gateway
    /// takes is queued there, not sent (RP-3 §5.5, RP-7 §3.6).
    case welcome(online: Bool)
    /// The waiting list, from `WELCOME`.
    case listed([WaitingEntry])
    /// A whole message arrived and checked (RP-2 §3), with its serial when it had one. It is in
    /// the next `RECEIPT`: the program stores it durably before that is sent (RP-3 §5.4).
    /// `air` is the air form as it arrived, which a station-to-station report carries (RP-5 §6.6).
    case received(serial: UInt64?, message: Message, air: Data)
    /// A message that arrived failed its check, or was refused, and is dropped.
    case failed(id: ContentID, code: ErrorCode)
    /// The other station holds one of our messages: it is delivered (RP-3 §5.5).
    case delivered(ContentID)
    /// The other station declined or failed one of our messages; it stays to be sent.
    case notTaken(id: ContentID, code: ErrorCode)
    /// The link broke with this much of a message held: offered under `partials` next time (RP-3 §7).
    case held(Partial)
    /// The other station proved who it is (RP-1 §6.5, RP-3 §10): its credential's body.
    case stationProved(Credential.Body)
    /// A note from the gateway for the operator (RP-3 §5.10).
    case notice(String)
    /// The other station sent `ERROR`.
    case error(code: ErrorCode, text: String?)
    /// The station called for station-to-station mail answered with a gateway's `WELCOME`, which
    /// carries no credential (RP-3 §5.2, §10); `refused` follows.
    case notAStation
    /// This station ended the session with `ERROR`: what the other station sent was refused.
    case refused(ErrorCode)
    /// A renewed credential, to use from the next session (RP-3 §5.8).
    case newCredential(Data)
    /// The session is over; the caller hangs up (RP-3 §8).
    case end
}
