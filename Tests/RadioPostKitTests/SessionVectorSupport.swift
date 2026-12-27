// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostVectors
import Testing

/// Reads CBOR diagnostic notation (RFC 8949 §8) as the vectors write it: maps, arrays,
/// integers, text, `h'…' ` byte strings, `true`, `false` and `null`.
struct DiagnosticParser {
    private let characters: [Character]
    private var position = 0

    static func parse(_ text: String) throws -> CBORValue {
        var parser = DiagnosticParser(characters: Array(text))
        let value = try parser.value()
        parser.skipSpace()
        guard parser.position == parser.characters.count else {
            throw VectorError.badShape("text after the value: \(text)")
        }
        return value
    }

    private init(characters: [Character]) {
        self.characters = characters
    }

    private mutating func skipSpace() {
        while position < characters.count, characters[position].isWhitespace { position += 1 }
    }

    private mutating func expect(_ character: Character) throws {
        skipSpace()
        guard position < characters.count, characters[position] == character else {
            throw VectorError.badShape("expected \(character) at \(position)")
        }
        position += 1
    }

    private mutating func consume(_ character: Character) -> Bool {
        skipSpace()
        guard position < characters.count, characters[position] == character else { return false }
        position += 1
        return true
    }

    private mutating func value() throws -> CBORValue {
        skipSpace()
        guard position < characters.count else { throw VectorError.badShape("ends early") }
        switch characters[position] {
        case "{": return try map()
        case "[": return try array()
        case "\"": return .text(try text())
        case "h": return try bytes()
        case "t", "f", "n": return try word()
        default: return try integer()
        }
    }

    private mutating func map() throws -> CBORValue {
        try expect("{")
        var entries: [CBORValue: CBORValue] = [:]
        if consume("}") { return .map(entries) }
        repeat {
            let key = try value()
            try expect(":")
            entries[key] = try value()
        } while consume(",")
        try expect("}")
        return .map(entries)
    }

    private mutating func array() throws -> CBORValue {
        try expect("[")
        var items: [CBORValue] = []
        if consume("]") { return .array(items) }
        repeat {
            items.append(try value())
        } while consume(",")
        try expect("]")
        return .array(items)
    }

    private mutating func text() throws -> String {
        try expect("\"")
        var result = ""
        while position < characters.count, characters[position] != "\"" {
            if characters[position] == "\\" { position += 1 }
            result.append(characters[position])
            position += 1
        }
        try expect("\"")
        return result
    }

    private mutating func bytes() throws -> CBORValue {
        position += 1
        try expect("'")
        var hex = ""
        while position < characters.count, characters[position] != "'" {
            hex.append(characters[position])
            position += 1
        }
        try expect("'")
        guard let data = Data(hexString: hex) else { throw VectorError.badShape("hex \(hex)") }
        return .bytes(data)
    }

    private mutating func word() throws -> CBORValue {
        for (word, value) in [("true", CBORValue.bool(true)), ("false", .bool(false)), ("null", .null)] {
            if String(characters[position...].prefix(word.count)) == word {
                position += word.count
                return value
            }
        }
        throw VectorError.badShape("unknown word at \(position)")
    }

    private mutating func integer() throws -> CBORValue {
        var digits = ""
        while position < characters.count, characters[position].isNumber || characters[position] == "-" {
            digits.append(characters[position])
            position += 1
        }
        guard let number = Int(digits) else { throw VectorError.badShape("number \(digits)") }
        return .int(number)
    }
}

/// What the replays need from the other vector files: keys, credentials, messages.
struct SessionWorld {
    let seeds: [String: Data]
    let postOffices: PostOfficeKeyStore
    let credentials: [String: Credential]
    let messages: [String: Message]

    init() throws {
        var seeds: [String: Data] = [:]
        var store = PostOfficeKeyStore()
        let keys = try VectorLoader.json(named: "keys") as! [String: Any]
        for key in keys["keys"] as! [[String: Any]] {
            let label = key["label"] as! String
            let seed = try #require(Data(hexString: key["seed_hex"] as! String))
            seeds[label] = seed
            if label.hasPrefix("po:") {
                let domain = String(label.split(separator: ":")[1])
                store.add(domain: domain, key: PostOfficeKey(
                    publicKey: try #require(Data(hexString: key["public_hex"] as! String)),
                    notBefore: UInt64(key["not_before"] as! Int),
                    notAfter: UInt64(key["not_after"] as! Int)
                ))
            }
        }
        var credentials: [String: Credential] = [:]
        let credentialRoot = try VectorLoader.json(named: "credentials") as! [String: Any]
        for entry in credentialRoot["credentials"] as! [[String: Any]] {
            let bytes = try #require(Data(hexString: entry["credential_hex"] as! String))
            guard let credential = Credential(bytes: bytes) else {
                throw VectorError.badShape("credential \(entry["name"] as! String)")
            }
            credentials[entry["name"] as! String] = credential
        }
        var messages: [String: Message] = [:]
        for entry in try MessageVectorSupport.entries() {
            messages[entry.name] = try MessageVectorSupport.message(entry)
        }
        self.seeds = seeds
        self.postOffices = store
        self.credentials = credentials
        self.messages = messages
    }

    var trust: StationTrust {
        StationTrust(postOffices: postOffices)
    }

    func credential(_ name: String) -> Credential {
        credentials[name]!
    }

    /// The session vectors send uncompressed, so that whole sessions are byte for byte.
    func outgoing(_ name: String) -> OutgoingMessage {
        OutgoingMessage(message: messages[name]!, compression: .none)
    }

    func id(_ name: String) -> ContentID {
        messages[name]!.contentID
    }

    /// A signer holding the device key `label`, which signs as CryptoKit does.
    func signer(_ label: String) throws -> Ed25519.PrivateKeySigner {
        try Ed25519.PrivateKeySigner(seed: seeds[label]!)
    }

    /// A signer that returns the vector's signatures, once it has checked that the kit signed
    /// what the vector's key signed: CryptoKit signatures may be hedged (SPEC_NOTES).
    func replaySigner(_ label: String, signatures: [Data]) throws -> ReplaySigner {
        ReplaySigner(publicKey: try signer(label).publicKey, signatures: signatures)
    }
}

/// Signs by finding, among the vector's signatures, the one that verifies over the kit's signed input.
struct ReplaySigner: Signer {
    struct NoMatchingSignature: Error {}

    let publicKey: Data
    let signatures: [Data]

    func sign(_ message: Data) throws -> Data {
        let verifier = Ed25519.Verifier()
        guard let match = signatures.first(where: {
            verifier.verify(signature: $0, over: message, publicKey: publicKey)
        }) else {
            throw NoMatchingSignature()
        }
        return match
    }
}

/// One transmission of a session vector: who wrote it, its bytes, and how many the other
/// station received (fewer when the link broke, RP-3 §7).
struct Turn {
    let from: String
    let bytes: Data
    let receivedCount: Int

    var received: Data {
        bytes.prefix(receivedCount)
    }

    /// The PDUs of the whole transmission.
    var pdus: [PDU] {
        var deframer = Deframer()
        deframer.push(bytes)
        var pdus: [PDU] = []
        while let next = deframer.next(maxPDU: Framing.largestPDU) {
            if case .success(let pdu) = next { pdus.append(pdu) }
        }
        return pdus
    }

    static func turns(of session: [String: Any]) throws -> [Turn] {
        try (session["transmissions"] as! [[String: Any]]).map { entry in
            let bytes = try #require(Data(hexString: entry["bytes_hex"] as! String))
            let broken = entry["broken"] as? [String: Any]
            return Turn(
                from: entry["from"] as! String,
                bytes: bytes,
                receivedCount: (broken?["received_bytes"] as? Int) ?? bytes.count
            )
        }
    }
}

/// The signatures a station wrote in its own transmissions: `HELLO` and `WELCOME` key 15, `AUTH` key 1.
func signatures(in turns: [Turn], from station: String) -> [Data] {
    turns.filter { $0.from == station }.flatMap(\.pdus).compactMap { pdu in
        switch pdu.type {
        case .hello, .welcome: pdu[15]?.dataValue
        case .auth: pdu[1]?.dataValue
        default: nil
        }
    }
}

/// The nonce in a session's `HELLO`: a random input, taken as the vector drew it.
func nonce(of first: Turn) throws -> Data {
    let hello = try #require(first.pdus.first)
    return try #require(hello[7]?.dataValue)
}

/// Either engine, driven the same way by `replay`.
protocol ReplayEngine {
    mutating func start() throws -> Data
    mutating func feed(_ bytes: Data) -> [SessionEvent]
    mutating func nextTransmission() -> Data?
}

extension CallerEngine: ReplayEngine {
    mutating func start() throws -> Data { try hello() }
    mutating func feed(_ bytes: Data) -> [SessionEvent] { receive(bytes) }
    mutating func nextTransmission() -> Data? { transmit() }
}

extension CalledEngine: ReplayEngine {
    mutating func start() throws -> Data { Data() }
    mutating func feed(_ bytes: Data) -> [SessionEvent] { receive(bytes) }
    mutating func nextTransmission() -> Data? { transmit() }
}

/// Plays one side of a session vector (vectors/README.md, "Replay"): feeds the other side's bytes one
/// at a time, and requires its own side's bytes exactly, and nothing early. Returns every event.
func replay<Engine: ReplayEngine>(
    _ engine: inout Engine,
    turns: [Turn],
    as station: String,
    sendsHello: Bool
) throws -> [SessionEvent] {
    var events: [SessionEvent] = []
    for (index, turn) in turns.enumerated() {
        let number = index + 1
        if turn.from == station {
            let written: Data
            if sendsHello && index == 0 {
                written = try engine.start()
            } else {
                let due = engine.nextTransmission()
                written = try #require(due, "a transmission due: \(number)")
            }
            #expect(written.lowercaseHex == turn.bytes.lowercaseHex, "transmission \(number)")
        } else {
            let heard = turn.received
            for offset in heard.indices {
                events.append(contentsOf: engine.feed(Data([heard[offset]])))
                if offset + 1 < heard.endIndex {
                    #expect(engine.nextTransmission() == nil, "answered early, in transmission \(number)")
                }
            }
        }
    }
    return events
}

extension Array where Element == SessionEvent {
    var delivered: [ContentID] {
        compactMap { if case .delivered(let id) = $0 { id } else { nil } }
    }

    var received: [(serial: UInt64?, id: ContentID)] {
        compactMap {
            if case .received(let serial, let message, _) = $0 { (serial, message.contentID) } else { nil }
        }
    }

    var held: [Partial] {
        compactMap { if case .held(let partial) = $0 { partial } else { nil } }
    }

    var listed: [WaitingEntry] {
        flatMap { event -> [WaitingEntry] in
            if case .listed(let entries) = event { entries } else { [] }
        }
    }
}
