// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension ErrorCode: Error {}

/// A PDU: a CBOR map (RP-0 §4.1) whose key 0 is the type (RP-3 §2, §4).
///
/// Keys the kit does not know are kept and encoded again.
public struct PDU: Sendable, Hashable {
    /// RP-3 §2: the key that holds the PDU type.
    public static let typeKey: UInt64 = 0

    public let type: PDUType
    /// The whole map, key 0 included.
    public let cbor: CBORValue

    public init(type: PDUType, fields: [UInt64: CBORValue] = [:]) {
        var map: [CBORValue: CBORValue] = [.unsigned(Self.typeKey): .unsigned(type.rawValue)]
        for (key, value) in fields {
            map[.unsigned(key)] = value
        }
        self.type = type
        self.cbor = .map(map)
    }

    /// A PDU from a decoded value.
    ///
    /// - Throws: `malformed` when it is not a map, or its key 0 is not a type RP-3 defines (§2).
    public init(cbor value: CBORValue) throws(ErrorCode) {
        guard case .map = value,
              let raw = value[Self.typeKey]?.uint,
              let type = PDUType(rawValue: raw)
        else {
            throw .malformed
        }
        self.type = type
        self.cbor = value
    }

    /// A PDU from its deterministic CBOR (RP-3 §2).
    ///
    /// - Throws: `malformed` for bytes that are not deterministic CBOR, or not a PDU.
    public init(decoding data: Data) throws(ErrorCode) {
        let value: CBORValue
        do {
            value = try CBOR.decode(data)
        } catch {
            throw .malformed
        }
        try self.init(cbor: value)
    }

    /// The PDU's deterministic encoding, without framing.
    public var encoded: Data {
        CBOR.encode(cbor)
    }

    public subscript(key: UInt64) -> CBORValue? {
        cbor[key]
    }

    /// The PDU with `key` set (or removed, when `value` is nil).
    func setting(_ key: UInt64, to value: CBORValue?) -> PDU {
        guard var map = cbor.mapValue else { return self }
        map[.unsigned(key)] = value
        return PDU(unchecked: type, map: map)
    }

    private init(unchecked type: PDUType, map: [CBORValue: CBORValue]) {
        self.type = type
        self.cbor = .map(map)
    }
}

// MARK: - Keys

/// RP-3 §5.1: `HELLO` keys.
enum HelloKey {
    static let versions: UInt64 = 1
    static let role: UInt64 = 2
    static let address: UInt64 = 3
    static let operatorCallsign: UInt64 = 4
    static let gateway: UInt64 = 5
    static let time: UInt64 = 6
    static let nonce: UInt64 = 7
    static let offers: UInt64 = 8
    static let cursor: UInt64 = 9
    static let auto: UInt64 = 10
    static let partials: UInt64 = 11
    static let caps: UInt64 = 12
    static let credential: UInt64 = 13
    static let credentialHash: UInt64 = 14
    static let signature: UInt64 = 15
}

/// RP-3 §5.2: `WELCOME` keys.
enum WelcomeKey {
    static let version: UInt64 = 1
    static let session: UInt64 = 2
    static let status: UInt64 = 3
    static let challenge: UInt64 = 4
    static let accept: UInt64 = 5
    static let decline: UInt64 = 6
    static let waiting: UInt64 = 7
    static let more: UInt64 = 8
    static let caps: UInt64 = 9
    static let time: UInt64 = 10
    static let online: UInt64 = 11
    static let cached: UInt64 = 12
    static let credential: UInt64 = 13
    static let signature: UInt64 = 15
}

/// RP-3 §5.4: `MSG` keys.
enum MsgKey {
    static let id: UInt64 = 1
    static let offset: UInt64 = 2
    static let total: UInt64 = 3
    static let data: UInt64 = 4
    static let serial: UInt64 = 5
}

/// RP-3 §5.5: `RECEIPT` keys.
enum ReceiptKey {
    static let complete: UInt64 = 1
    static let partial: UInt64 = 2
    static let failed: UInt64 = 3
}

/// RP-3 §5.6: `REQUEST` keys.
enum RequestKey {
    static let send: UInt64 = 1
    static let files: UInt64 = 2
    static let more: UInt64 = 3
    static let ids: UInt64 = 4
}

/// RP-3 §5.9: `ERROR` keys.
enum ErrorKey {
    static let code: UInt64 = 1
    static let text: UInt64 = 2
    static let id: UInt64 = 3
    static let fatal: UInt64 = 4
}

/// RP-3 §5.11: `APPLY` keys.
enum ApplyKey {
    static let versions: UInt64 = 1
    static let gateway: UInt64 = 2
    static let callsign: UInt64 = 3
    static let address: UInt64 = 4
    static let operatorCallsign: UInt64 = 5
    static let name: UInt64 = 6
    static let device: UInt64 = 7
    static let signature: UInt64 = 8
    static let tag: UInt64 = 9
    static let application: UInt64 = 10
}

/// RP-3 §5.12: `APPLIED` keys.
enum AppliedKey {
    static let status: UInt64 = 1
    static let application: UInt64 = 2
    static let expires: UInt64 = 3
    static let credential: UInt64 = 4
    static let text: UInt64 = 5
    static let keys: UInt64 = 6
    static let api: UInt64 = 7
    static let time: UInt64 = 8
}

/// RP-3 §5.3, §5.8, §5.10: the single key of `AUTH`, `CREDENTIAL` and `NOTICE`.
enum SingleKey {
    static let value: UInt64 = 1
}

// MARK: - Making PDUs

/// RP-3 §5.1: what `HELLO` says. Optional fields are left out of the PDU when nil.
public struct HelloFields: Sendable {
    /// RP-3 §5.1 key 2.
    public enum Role: UInt64, Sendable {
        case client = 0
        case gatewayForwarding = 1
    }

    public var versions: ClosedRange<UInt64>
    public var role: Role
    public var address: String
    public var operatorCallsign: String
    public var gateway: String
    public var time: UInt64
    public var nonce: Data
    public var offers: [Offer]
    public var cursor: UInt64
    public var auto: UInt64
    public var partials: [PartialReference]
    public var caps: Caps?
    public var credential: Data?
    public var credentialHash: Data?
    public var signature: Data?

    public init(
        versions: ClosedRange<UInt64> = SessionVersion.current...SessionVersion.current,
        role: Role = .client,
        address: String,
        operatorCallsign: String,
        gateway: String,
        time: UInt64,
        nonce: Data,
        offers: [Offer] = [],
        cursor: UInt64 = 0,
        auto: UInt64 = 0,
        partials: [PartialReference] = [],
        caps: Caps? = nil,
        credential: Data? = nil,
        credentialHash: Data? = nil,
        signature: Data? = nil
    ) {
        self.versions = versions
        self.role = role
        self.address = address
        self.operatorCallsign = operatorCallsign
        self.gateway = gateway
        self.time = time
        self.nonce = nonce
        self.offers = offers
        self.cursor = cursor
        self.auto = auto
        self.partials = partials
        self.caps = caps
        self.credential = credential
        self.credentialHash = credentialHash
        self.signature = signature
    }
}

/// RP-3 §5.2: what `WELCOME` says.
public struct WelcomeFields: Sendable {
    /// RP-3 §5.2 key 3.
    public enum Status: UInt64, Sendable {
        case ready = 0
        case sign = 1
        case credential = 2
    }

    public var version: UInt64
    public var session: Data
    public var status: Status
    public var challenge: Data?
    public var accept: [PartialReference]
    public var decline: [Decline]
    public var waiting: [WaitingEntry]
    public var more: UInt64
    public var caps: Caps?
    public var time: UInt64
    public var online: Bool
    public var cached: Bool
    public var credential: Data?
    public var signature: Data?

    public init(
        version: UInt64 = SessionVersion.current,
        session: Data,
        status: Status,
        challenge: Data? = nil,
        accept: [PartialReference] = [],
        decline: [Decline] = [],
        waiting: [WaitingEntry] = [],
        more: UInt64 = 0,
        caps: Caps? = nil,
        time: UInt64,
        online: Bool,
        cached: Bool,
        credential: Data? = nil,
        signature: Data? = nil
    ) {
        self.version = version
        self.session = session
        self.status = status
        self.challenge = challenge
        self.accept = accept
        self.decline = decline
        self.waiting = waiting
        self.more = more
        self.caps = caps
        self.time = time
        self.online = online
        self.cached = cached
        self.credential = credential
        self.signature = signature
    }
}

extension PDU {
    /// RP-3 §5.1.
    public static func hello(_ hello: HelloFields) -> PDU {
        var fields: [UInt64: CBORValue] = [
            HelloKey.versions: [.unsigned(hello.versions.lowerBound), .unsigned(hello.versions.upperBound)],
            HelloKey.role: .unsigned(hello.role.rawValue),
            HelloKey.address: .text(hello.address),
            HelloKey.operatorCallsign: .text(hello.operatorCallsign),
            HelloKey.gateway: .text(hello.gateway),
            HelloKey.time: .unsigned(hello.time),
            HelloKey.nonce: .bytes(hello.nonce),
            HelloKey.offers: .array(hello.offers.map(\.cbor)),
            HelloKey.cursor: .unsigned(hello.cursor),
            HelloKey.auto: .unsigned(hello.auto),
        ]
        if !hello.partials.isEmpty {
            fields[HelloKey.partials] = .array(hello.partials.map(\.cbor))
        }
        fields[HelloKey.caps] = hello.caps?.cbor
        fields[HelloKey.credential] = hello.credential.map { .bytes($0) }
        fields[HelloKey.credentialHash] = hello.credentialHash.map { .bytes($0) }
        fields[HelloKey.signature] = hello.signature.map { .bytes($0) }
        return PDU(type: .hello, fields: fields)
    }

    /// RP-3 §5.2. `accept`, `decline`, `waiting` and `more` go in only when `status` is `ready`.
    public static func welcome(_ welcome: WelcomeFields) -> PDU {
        var fields: [UInt64: CBORValue] = [
            WelcomeKey.version: .unsigned(welcome.version),
            WelcomeKey.session: .bytes(welcome.session),
            WelcomeKey.status: .unsigned(welcome.status.rawValue),
            WelcomeKey.time: .unsigned(welcome.time),
            WelcomeKey.online: .bool(welcome.online),
            WelcomeKey.cached: .bool(welcome.cached),
        ]
        fields[WelcomeKey.challenge] = welcome.challenge.map { .bytes($0) }
        if welcome.status == .ready {
            fields[WelcomeKey.accept] = .array(welcome.accept.map(\.cbor))
            fields[WelcomeKey.decline] = .array(welcome.decline.map(\.cbor))
            fields[WelcomeKey.waiting] = .array(welcome.waiting.map(\.cbor))
            fields[WelcomeKey.more] = .unsigned(welcome.more)
        }
        fields[WelcomeKey.caps] = welcome.caps?.cbor
        fields[WelcomeKey.credential] = welcome.credential.map { .bytes($0) }
        fields[WelcomeKey.signature] = welcome.signature.map { .bytes($0) }
        return PDU(type: .welcome, fields: fields)
    }

    /// RP-3 §5.3.
    public static func auth(signature: Data) -> PDU {
        PDU(type: .auth, fields: [SingleKey.value: .bytes(signature)])
    }

    /// RP-3 §5.4. `serial` is the gateway's, and absent for a local message.
    public static func msg(id: ContentID, offset: UInt64, total: UInt64, data: Data, serial: UInt64? = nil) -> PDU {
        var fields: [UInt64: CBORValue] = [
            MsgKey.id: .bytes(id.bytes),
            MsgKey.offset: .unsigned(offset),
            MsgKey.total: .unsigned(total),
            MsgKey.data: .bytes(data),
        ]
        fields[MsgKey.serial] = serial.map { .unsigned($0) }
        return PDU(type: .msg, fields: fields)
    }

    /// RP-3 §5.5. Empty lists are left out.
    public static func receipt(
        complete: [ContentID] = [],
        partial: [PartialReference] = [],
        failed: [Decline] = []
    ) -> PDU {
        var fields: [UInt64: CBORValue] = [:]
        if !complete.isEmpty { fields[ReceiptKey.complete] = .array(complete.map { .bytes($0.bytes) }) }
        if !partial.isEmpty { fields[ReceiptKey.partial] = .array(partial.map(\.cbor)) }
        if !failed.isEmpty { fields[ReceiptKey.failed] = .array(failed.map(\.cbor)) }
        return PDU(type: .receipt, fields: fields)
    }

    /// RP-3 §5.6. Empty lists and a false `more` are left out.
    public static func request(
        send: [UInt64] = [],
        files: [HeldFileRequest] = [],
        more: Bool = false,
        ids: [ContentID] = []
    ) -> PDU {
        var fields: [UInt64: CBORValue] = [:]
        if !send.isEmpty { fields[RequestKey.send] = .array(send.map { .unsigned($0) }) }
        if !files.isEmpty { fields[RequestKey.files] = .array(files.map(\.cbor)) }
        if more { fields[RequestKey.more] = .bool(true) }
        if !ids.isEmpty { fields[RequestKey.ids] = .array(ids.map { .bytes($0.bytes) }) }
        return PDU(type: .request, fields: fields)
    }

    /// RP-3 §5.7.
    public static var done: PDU {
        PDU(type: .done)
    }

    /// RP-3 §5.9.
    public static func error(code: ErrorCode, text: String? = nil, id: ContentID? = nil, fatal: Bool? = nil) -> PDU {
        var fields: [UInt64: CBORValue] = [ErrorKey.code: .unsigned(code.rawValue)]
        fields[ErrorKey.text] = text.map { .text($0) }
        fields[ErrorKey.id] = id.map { .bytes($0.bytes) }
        fields[ErrorKey.fatal] = fatal.map { .bool($0) }
        return PDU(type: .error, fields: fields)
    }

    /// RP-3 §5.8.
    public static func credential(_ credential: Data) -> PDU {
        PDU(type: .credential, fields: [SingleKey.value: .bytes(credential)])
    }

    /// RP-3 §5.10.
    public static func notice(_ text: String) -> PDU {
        PDU(type: .notice, fields: [SingleKey.value: .text(text)])
    }
}

// MARK: - Reading PDUs

extension PDU {
    func uint(_ key: UInt64) -> UInt64? {
        self[key]?.uint
    }

    func text(_ key: UInt64) -> String? {
        self[key]?.stringValue
    }

    func data(_ key: UInt64) -> Data? {
        self[key]?.dataValue
    }

    func bool(_ key: UInt64) -> Bool? {
        self[key]?.boolValue
    }

    /// The content IDs of an array of byte strings; entries that are not IDs are skipped.
    func contentIDs(_ key: UInt64) -> [ContentID] {
        (self[key]?.arrayValue ?? []).compactMap { $0.dataValue.flatMap { ContentID(bytes: $0) } }
    }

    /// The `[id, n]` pairs under a key (`accept`, `partials`, `partial`); malformed pairs are skipped.
    func idPairs(_ key: UInt64) -> [(id: ContentID, value: UInt64)] {
        (self[key]?.arrayValue ?? []).compactMap { pair in
            guard let items = pair.arrayValue, items.count == 2,
                  let id = items[0].dataValue.flatMap({ ContentID(bytes: $0) }),
                  let value = items[1].uint
            else { return nil }
            return (id, value)
        }
    }
}
