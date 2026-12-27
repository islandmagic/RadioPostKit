// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A line or request an adapter turns down: the `error` to answer it with (RP-4 §2).
public struct RPMIRejection: Error, Sendable, Hashable {
    public let event: RPMIEvent

    public init(id: RPMIIdentifier?, code: RPMIErrorCode, text: String) {
        self.event = .error(id: id, code: code, text: text)
    }
}

/// RPMI's lines (RP-4 §2): one JSON object a line, its `op`, its `id`, and its `data` in standard
/// base64 with padding.
public enum RPMIWire {
    /// The protocol version this kit speaks (RP-4's header).
    public static let version = 1
    /// The adapter's port on the loopback interface (RP-4 §2).
    public static let defaultPort: UInt16 = 8600
    /// The most a line may hold: a `send` of `max_queue` bytes is well under it.
    public static let maximumLineBytes = 1 << 20

    // MARK: - base64

    private static let base64Alphabet = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8
    )
    private static let padding = UInt8(ascii: "=")
    private static let longestPadding = 2

    /// Standard base64 with padding (RFC 4648 §4).
    public static func encodeData(_ data: Data) -> String {
        data.base64EncodedString()
    }

    /// The bytes of a `data` member, or nil when it is not standard base64 with padding: the
    /// base64url alphabet, a missing `=`, and anything but a string are all refused (RP-4 §2).
    public static func decodeData(_ value: JSONValue) -> Data? {
        guard let text = value.stringValue else { return nil }
        let bytes = Array(text.utf8)
        guard bytes.count.isMultiple(of: 4) else { return nil }
        let padded = bytes.reversed().prefix { $0 == padding }.count
        guard padded <= longestPadding, bytes.dropLast(padded).allSatisfy(base64Alphabet.contains) else { return nil }
        return Data(base64Encoded: text)
    }

    // MARK: - lines

    /// One line of JSON Lines, without its LF.
    public static func line(of message: RPMIMessage) -> String {
        message.json.serialized(leading: [RPMIMessage.opMember, RPMIMessage.idMember])
    }

    public static func line(of request: RPMIRequestMessage) -> String {
        line(of: request.message)
    }

    public static func line(of event: RPMIEvent) -> String {
        line(of: event.message)
    }

    /// RP-4 §2: the message a line holds, or the rejection to answer it with: `malformed` for a
    /// line that is not a JSON object with a string `op`, whose `id` is neither a string nor an
    /// integer, or whose `data` is not standard base64 with padding. The `error` carries the `id`
    /// when it could be read. The checks come in that order.
    public static func parse(line: String) -> Result<RPMIMessage, RPMIRejection> {
        let value: JSONValue
        do {
            value = try JSONValue(parsing: line)
        } catch let error as JSONParseError {
            let text = error.isIJsonViolation ? "not I-JSON" : "not JSON"
            return .failure(RPMIRejection(id: nil, code: .malformed, text: text))
        } catch {
            return .failure(RPMIRejection(id: nil, code: .malformed, text: "not JSON"))
        }
        guard case .object(let members) = value else {
            return .failure(RPMIRejection(id: nil, code: .malformed, text: "not a JSON object"))
        }
        let message = RPMIMessage(members: members)
        if let rawID = members[RPMIMessage.idMember], RPMIIdentifier(json: rawID) == nil {
            return .failure(RPMIRejection(id: nil, code: .malformed, text: "`id` is neither a string nor an integer"))
        }
        guard message.op != nil else {
            return .failure(RPMIRejection(id: message.id, code: .malformed, text: "no `op`"))
        }
        if let data = members["data"], decodeData(data) == nil {
            return .failure(RPMIRejection(
                id: message.id, code: .malformed, text: "`data` is not standard base64 with padding"
            ))
        }
        return .success(message)
    }

    /// RP-4 §2, §3: what an adapter checks of a message `parse(line:)` read before it acts on it,
    /// in order: `hello` first (`refused`), an `op` it knows (`unsupported`), and the members its
    /// request needs, of their types (`malformed`).
    public static func admit(_ message: RPMIMessage, helloSaid: Bool) -> Result<RPMIRequestMessage, RPMIRejection> {
        let op = message.op ?? ""
        if !helloSaid && op != "hello" {
            return .failure(RPMIRejection(id: message.id, code: .refused, text: "hello first"))
        }
        do {
            guard let request = try RPMIRequestMessage(message: message) else {
                return .failure(RPMIRejection(id: message.id, code: .unsupported, text: "no op \(op)"))
            }
            return .success(request)
        } catch {
            return .failure(RPMIRejection(id: message.id, code: .malformed, text: error.text))
        }
    }

    /// Whether a host speaking versions `lowest` to `highest` and this kit have one in common (§3).
    public static func speaks(lowest: Int, highest: Int) -> Bool {
        lowest <= version && version <= highest
    }
}

/// Splits a stream of bytes into the lines of RP-4 §2: UTF-8, each ended by LF. A line that grows
/// past `RPMIWire.maximumLineBytes` is reported once as refused, and the rest of it is dropped up to
/// its LF, so the reader goes on with the next.
public struct RPMILineBuffer: Sendable {
    public enum Reading: Sendable, Hashable {
        case line(String)
        /// A line longer than RP-4 allows, or one that is not UTF-8.
        case refused
    }

    private static let lineFeed = UInt8(ascii: "\n")
    private var held = Data()
    private var dropping = false
    private let maximum: Int

    public init(maximumLineBytes: Int = RPMIWire.maximumLineBytes) {
        self.maximum = maximumLineBytes
    }

    /// The lines that bytes complete, in order.
    public mutating func push(_ bytes: Data) -> [Reading] {
        var readings: [Reading] = []
        var rest = bytes[...]
        while !rest.isEmpty {
            guard let end = rest.firstIndex(of: Self.lineFeed) else {
                hold(rest, into: &readings)
                break
            }
            let piece = rest[rest.startIndex..<end]
            rest = rest[rest.index(after: end)...]
            if !dropping {
                hold(piece, into: &readings)
            }
            if dropping {
                dropping = false
            } else {
                readings.append(contentsOf: complete())
            }
        }
        return readings
    }

    private mutating func hold(_ piece: Data.SubSequence, into readings: inout [Reading]) {
        guard !dropping else { return }
        held.append(contentsOf: piece)
        if held.count > maximum {
            held = Data()
            dropping = true
            readings.append(.refused)
        }
    }

    private mutating func complete() -> [Reading] {
        defer { held = Data() }
        guard let line = String(data: held, encoding: .utf8) else { return [.refused] }
        return [.line(line)]
    }
}
