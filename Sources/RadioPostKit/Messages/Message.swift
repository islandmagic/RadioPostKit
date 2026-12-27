// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Message flag bits (RP-2 §2 key 11). Unknown bits are kept.
public struct MessageFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    /// Quoted history was removed; the full text is held at the post office.
    public static let trimmed = MessageFlags(rawValue: 1)
    /// Some attachments are held at the post office (key 12).
    public static let held = MessageFlags(rawValue: 2)
}

/// A message could not be read as RP-2 §2–§5 define it. Usually `malformed`;
/// an inflate past 16 MiB is `too-large` (RP-2 §5, RP-0 §9.3).
public struct MessageError: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    public let code: ErrorCode

    public init(_ reason: String, code: ErrorCode = .malformed) {
        self.reason = reason
        self.code = code
    }

    public var description: String { reason }
}

/// A RadioPost message: a CBOR map (RP-2 §2).
///
/// Unknown keys, here and inside files, held files and forms, are kept and encoded
/// again: they are part of the message and of its content ID (RP-2 §2, RP-0 §4.1).
public struct Message: Sendable, Hashable {
    public static let formatVersion: UInt64 = 1
    public static let replyToByteCount = ContentID.byteCount

    /// RP-2 §2 `priority` values.
    public enum Priority {
        public static let routine: UInt64 = 0
        public static let priority: UInt64 = 1
        public static let emergency: UInt64 = 2
    }

    /// An attachment carried in the message (RP-2 §2).
    public struct File: Sendable, Hashable {
        public var name: String
        public var type: String
        public var data: Data
        public var unknown: [CBORValue: CBORValue]

        public init(name: String, type: String, data: Data, unknown: [CBORValue: CBORValue] = [:]) {
            self.name = name
            self.type = type
            self.data = data
            self.unknown = unknown
        }
    }

    /// An attachment held at the post office, not carried (RP-2 §2).
    public struct HeldFile: Sendable, Hashable {
        public var name: String
        public var type: String
        public var size: UInt64
        public var ref: Data
        /// The post office does not send this one by radio, whatever the client asks: do not offer
        /// to fetch it. Only `true` is ever sent; any other value on the wire stays in `unknown`,
        /// so that the content ID holds.
        public var tooLarge: Bool
        public var unknown: [CBORValue: CBORValue]

        public init(
            name: String,
            type: String,
            size: UInt64,
            ref: Data,
            tooLarge: Bool = false,
            unknown: [CBORValue: CBORValue] = [:]
        ) {
            self.name = name
            self.type = type
            self.size = size
            self.ref = ref
            self.tooLarge = tooLarge
            self.unknown = unknown
        }
    }

    /// A filled-in form: its template's fingerprint and its values by field number (RP-2 §8.2).
    public struct Form: Sendable, Hashable {
        public var template: Data
        public var values: [UInt64: CBORValue]
        public var unknown: [CBORValue: CBORValue]

        public init(template: Data, values: [UInt64: CBORValue], unknown: [CBORValue: CBORValue] = [:]) {
            self.template = template
            self.values = values
            self.unknown = unknown
        }
    }

    public var version: UInt64
    public var from: String
    public var to: [String]
    public var cc: [String]?
    public var date: UInt64
    public var subject: String
    public var body: String
    public var files: [File]?
    public var priority: UInt64?
    public var replyTo: Data?
    public var flags: MessageFlags?
    public var held: [HeldFile]?
    public var form: Form?
    /// Keys the kit does not know (0 and 14 up, text keys), kept for the content ID.
    public var unknown: [CBORValue: CBORValue]

    public init(
        version: UInt64 = Message.formatVersion,
        from: String,
        to: [String],
        cc: [String]? = nil,
        date: UInt64,
        subject: String,
        body: String,
        files: [File]? = nil,
        priority: UInt64? = nil,
        replyTo: Data? = nil,
        flags: MessageFlags? = nil,
        held: [HeldFile]? = nil,
        form: Form? = nil,
        unknown: [CBORValue: CBORValue] = [:]
    ) {
        self.version = version
        self.from = from
        self.to = to
        self.cc = cc
        self.date = date
        self.subject = subject
        self.body = body
        self.files = files
        self.priority = priority
        self.replyTo = replyTo
        self.flags = flags
        self.held = held
        self.form = form
        self.unknown = unknown
    }

    // MARK: - Encoding (RP-2 §2, §3)

    /// The message as a CBOR map.
    public var cbor: CBORValue {
        var map = unknown
        map[Key.version] = .unsigned(version)
        map[Key.from] = .text(from)
        map[Key.to] = Self.textArray(to)
        if let cc { map[Key.cc] = Self.textArray(cc) }
        map[Key.date] = .unsigned(date)
        map[Key.subject] = .text(subject)
        map[Key.body] = .text(body)
        if let files { map[Key.files] = .array(files.map(\.cbor)) }
        if let priority { map[Key.priority] = .unsigned(priority) }
        if let replyTo { map[Key.replyTo] = .bytes(replyTo) }
        if let flags { map[Key.flags] = .unsigned(flags.rawValue) }
        if let held { map[Key.held] = .array(held.map(\.cbor)) }
        if let form { map[Key.form] = form.cbor }
        return .map(map)
    }

    /// The canonical encoding: deterministic CBOR, uncompressed (RP-2 §3).
    public var canonicalEncoding: Data {
        CBOR.encode(cbor)
    }

    /// `SHA-256(canonical encoding)[0:12]` (RP-2 §3).
    public var contentID: ContentID {
        ContentID.of(canonicalEncoding: canonicalEncoding)
    }

    // MARK: - Decoding

    /// Read a message from its canonical encoding. Refuses anything not already in
    /// deterministic form (RP-2 §3, RP-0 §4.1).
    public init(canonicalEncoding data: Data) throws {
        let value: CBORValue
        do {
            value = try CBOR.decode(data)
        } catch let error as CBORError {
            throw MessageError("not deterministic CBOR: \(error.reason)")
        }
        try self.init(cbor: value)
    }

    /// Read a message from a decoded CBOR map (RP-2 §2).
    public init(cbor value: CBORValue) throws {
        guard case .map(var map) = value else {
            throw MessageError("a message is a map")
        }
        let version = try Self.require(&map, Key.version, as: \.uint, "v")
        guard version == Self.formatVersion else {
            throw MessageError("format version \(version) is not 1")
        }
        self.version = version
        self.from = try Self.require(&map, Key.from, as: \.stringValue, "from")
        self.to = try Self.requireTexts(&map, Key.to, "to")
        self.cc = try Self.optionalTexts(&map, Key.cc, "cc")
        self.date = try Self.require(&map, Key.date, as: \.uint, "date")
        self.subject = try Self.require(&map, Key.subject, as: \.stringValue, "subject")
        self.body = try Self.require(&map, Key.body, as: \.stringValue, "body")
        self.files = try Self.optionalItems(&map, Key.files, "files", File.init(cbor:))
        self.priority = try Self.optional(&map, Key.priority, as: \.uint, "priority")
        self.replyTo = try Self.optionalReplyTo(&map)
        self.flags = try Self.optional(&map, Key.flags, as: \.uint, "flags").map(MessageFlags.init(rawValue:))
        self.held = try Self.optionalItems(&map, Key.held, "held", HeldFile.init(cbor:))
        self.form = try map.removeValue(forKey: Key.form).map(Form.init(cbor:))
        // Empty `to`/`cc` and non-NFC text are taken as they are (RP-2 §2).
        self.unknown = map
    }

    // MARK: - Keys

    /// RP-2 §2 keys.
    enum Key {
        static let version = CBORValue.unsigned(1)
        static let from = CBORValue.unsigned(2)
        static let to = CBORValue.unsigned(3)
        static let cc = CBORValue.unsigned(4)
        static let date = CBORValue.unsigned(5)
        static let subject = CBORValue.unsigned(6)
        static let body = CBORValue.unsigned(7)
        static let files = CBORValue.unsigned(8)
        static let priority = CBORValue.unsigned(9)
        static let replyTo = CBORValue.unsigned(10)
        static let flags = CBORValue.unsigned(11)
        static let held = CBORValue.unsigned(12)
        static let form = CBORValue.unsigned(13)
    }

    // MARK: - Helpers

    private static func textArray(_ items: [String]) -> CBORValue {
        .array(items.map(CBORValue.text))
    }

    private static func require<T>(
        _ map: inout [CBORValue: CBORValue],
        _ key: CBORValue,
        as read: (CBORValue) -> T?,
        _ name: String
    ) throws -> T {
        guard let value = map.removeValue(forKey: key) else {
            throw MessageError("\(name) is required")
        }
        guard let typed = read(value) else {
            throw MessageError("\(name) is the wrong type")
        }
        return typed
    }

    private static func optional<T>(
        _ map: inout [CBORValue: CBORValue],
        _ key: CBORValue,
        as read: (CBORValue) -> T?,
        _ name: String
    ) throws -> T? {
        guard let value = map.removeValue(forKey: key) else { return nil }
        guard let typed = read(value) else {
            throw MessageError("\(name) is the wrong type")
        }
        return typed
    }

    private static func texts(_ value: CBORValue) -> [String]? {
        guard let items = value.arrayValue else { return nil }
        let strings = items.compactMap(\.stringValue)
        return strings.count == items.count ? strings : nil
    }

    private static func requireTexts(
        _ map: inout [CBORValue: CBORValue],
        _ key: CBORValue,
        _ name: String
    ) throws -> [String] {
        try require(&map, key, as: texts, name)
    }

    private static func optionalTexts(
        _ map: inout [CBORValue: CBORValue],
        _ key: CBORValue,
        _ name: String
    ) throws -> [String]? {
        try optional(&map, key, as: texts, name)
    }

    private static func optionalItems<T>(
        _ map: inout [CBORValue: CBORValue],
        _ key: CBORValue,
        _ name: String,
        _ make: (CBORValue) throws -> T
    ) throws -> [T]? {
        guard let value = map.removeValue(forKey: key) else { return nil }
        guard let items = value.arrayValue else {
            throw MessageError("\(name) is the wrong type")
        }
        return try items.map(make)
    }

    private static func optionalReplyTo(_ map: inout [CBORValue: CBORValue]) throws -> Data? {
        guard let id = try optional(&map, Key.replyTo, as: \.dataValue, "reply_to") else { return nil }
        guard id.count == replyToByteCount else {
            throw MessageError("reply_to is \(replyToByteCount) bytes")
        }
        return id
    }
}

// MARK: - Nested maps

extension Message.File {
    fileprivate enum Key {
        static let name = CBORValue.unsigned(1)
        static let type = CBORValue.unsigned(2)
        static let data = CBORValue.unsigned(3)
    }

    var cbor: CBORValue {
        var map = unknown
        map[Key.name] = .text(name)
        map[Key.type] = .text(type)
        map[Key.data] = .bytes(data)
        return .map(map)
    }

    init(cbor value: CBORValue) throws {
        guard case .map(var map) = value,
              let name = map.removeValue(forKey: Key.name)?.stringValue,
              let type = map.removeValue(forKey: Key.type)?.stringValue,
              let data = map.removeValue(forKey: Key.data)?.dataValue
        else {
            throw MessageError("a file is a map of name, type and data")
        }
        self.init(name: name, type: type, data: data, unknown: map)
    }
}

extension Message.HeldFile {
    fileprivate enum Key {
        static let name = CBORValue.unsigned(1)
        static let type = CBORValue.unsigned(2)
        static let size = CBORValue.unsigned(3)
        static let ref = CBORValue.unsigned(4)
        static let tooLarge = CBORValue.unsigned(5)
    }

    var cbor: CBORValue {
        var map = unknown
        map[Key.name] = .text(name)
        map[Key.type] = .text(type)
        map[Key.size] = .unsigned(size)
        map[Key.ref] = .bytes(ref)
        if tooLarge { map[Key.tooLarge] = .bool(true) }
        return .map(map)
    }

    init(cbor value: CBORValue) throws {
        guard case .map(var map) = value,
              let name = map.removeValue(forKey: Key.name)?.stringValue,
              let type = map.removeValue(forKey: Key.type)?.stringValue,
              let size = map.removeValue(forKey: Key.size)?.uint,
              let ref = map.removeValue(forKey: Key.ref)?.dataValue
        else {
            throw MessageError("a held file is a map of name, type, size and ref")
        }
        let tooLarge = map[Key.tooLarge] == .bool(true)
        if tooLarge { map.removeValue(forKey: Key.tooLarge) }
        self.init(name: name, type: type, size: size, ref: ref, tooLarge: tooLarge, unknown: map)
    }
}

extension Message.Form {
    fileprivate enum Key {
        static let template = CBORValue.unsigned(1)
        static let values = CBORValue.unsigned(2)
    }

    var cbor: CBORValue {
        var map = unknown
        map[Key.template] = .bytes(template)
        map[Key.values] = .map(Dictionary(uniqueKeysWithValues: values.map { (CBORValue.unsigned($0.key), $0.value) }))
        return .map(map)
    }

    init(cbor value: CBORValue) throws {
        guard case .map(var map) = value,
              let template = map.removeValue(forKey: Key.template)?.dataValue,
              template.count == FormTemplate.fingerprintByteCount,
              let rawValues = map.removeValue(forKey: Key.values)?.mapValue
        else {
            throw MessageError("a form is a map of template and values")
        }
        var values: [UInt64: CBORValue] = [:]
        for (key, item) in rawValues {
            guard let number = key.uint else {
                throw MessageError("form values are keyed by field number")
            }
            values[number] = item
        }
        self.init(template: template, values: values, unknown: map)
    }
}
