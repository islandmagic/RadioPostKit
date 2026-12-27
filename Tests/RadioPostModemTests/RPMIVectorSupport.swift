// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostModem
import Testing
import RadioPostVectors

/// The `text` member is for people and need not match (rpmi-lines.json, rpmi-conversations.json).
let textMember: Set<String> = ["text"]

/// What the replays read of the vector files.
enum RPMIVectors {
    static func load(_ name: String) throws -> JSONValue {
        let data = try VectorLoader.data(named: name)
        return try JSONValue(parsing: String(decoding: data, as: UTF8.self))
    }

    /// `rpmi-lines.json`: a line, and the messages an adapter answers it with.
    struct LineCase: Sendable, CustomTestStringConvertible {
        let what: String
        let line: String
        let answers: [JSONValue]
        /// The cap whose adapters answer the request itself instead.
        let unless: String?

        var testDescription: String { what }
    }

    static func lineCases() throws -> [LineCase] {
        let file = try load("rpmi-lines")
        guard let lines = file["lines"]?.arrayValue else { throw VectorError.badShape("rpmi-lines: no `lines`") }
        return try lines.map { entry in
            guard let what = entry["what"]?.stringValue, let line = entry["line"]?.stringValue,
                  let answers = entry["answers"]?.arrayValue
            else { throw VectorError.badShape("rpmi-lines: an entry") }
            return LineCase(what: what, line: line, answers: answers, unless: entry["unless"]?.stringValue)
        }
    }

    /// One step of a conversation: a line on one station's connection, a connection opening or
    /// closing, or a note for people.
    enum Step: Sendable {
        case note(String)
        case opened(station: String, host: String)
        case closed(station: String, host: String)
        case toAdapter(station: String, host: String, message: JSONValue)
        case toHost(station: String, host: String, message: JSONValue)

        init(json: JSONValue) throws {
            if let note = json["note"]?.stringValue {
                self = .note(note)
                return
            }
            guard let station = json["station"]?.stringValue, let host = json["host"]?.stringValue else {
                throw VectorError.badShape("a step without its station and host")
            }
            if let connection = json["connection"]?.stringValue {
                self = connection == "opened" ? .opened(station: station, host: host) : .closed(station: station, host: host)
            } else if let message = json["message"], let direction = json["to"]?.stringValue {
                self = direction == "adapter"
                    ? .toAdapter(station: station, host: host, message: message)
                    : .toHost(station: station, host: host, message: message)
            } else {
                throw VectorError.badShape("a step that is none of the three")
            }
        }
    }

    struct Conversation: Sendable, CustomTestStringConvertible {
        let name: String
        let story: String
        let steps: [Step]
        /// The vectors' simulated modem, as the file's `modem` describes it.
        let frameBytes: Int
        let dialHz: Int
        /// The time its modem gives a station heard, in Unix seconds.
        let now: Int

        var testDescription: String { name }

        /// Each station's modem as the conversation shows it: its caps from its first `hello`
        /// answer, and its links' letter from its first `connected`.
        func configurations() -> [String: LoopbackConfiguration] {
            var found: [String: LoopbackConfiguration] = [:]
            var prefixes: [String: String] = [:]
            for case .toHost(let station, _, let message) in steps {
                if found[station] == nil, message["op"]?.stringValue == "hello", let modem = message["modem"]?.stringValue {
                    found[station] = LoopbackConfiguration(
                        modem: modem, caps: RPMICaps(json: message["caps"]), linkPrefix: "x",
                        frameBytes: frameBytes, dialHz: nil
                    )
                }
                if prefixes[station] == nil, message["op"]?.stringValue == "connected",
                   let link = message["link"]?.stringValue {
                    prefixes[station] = String(link.prefix { !$0.isNumber })
                }
            }
            for (station, var configuration) in found {
                configuration.linkPrefix = prefixes[station] ?? configuration.linkPrefix
                configuration.dialHz = configuration.caps.dial ? dialHz : nil
                found[station] = configuration
            }
            return found
        }
    }

    static func conversations() throws -> [Conversation] {
        let file = try load("rpmi-conversations")
        guard let modem = file["modem"], let frameBytes = modem["received_bytes_at_most"]?.intValue,
              let dialHz = modem["dial_hz"]?.intValue, let now = modem["now"]?.intValue,
              let conversations = file["conversations"]?.arrayValue
        else { throw VectorError.badShape("rpmi-conversations: no `modem` or `conversations`") }
        return try conversations.map { entry in
            guard let name = entry["name"]?.stringValue, let story = entry["story"]?.stringValue,
                  let steps = entry["steps"]?.arrayValue
            else { throw VectorError.badShape("rpmi-conversations: a conversation") }
            return Conversation(
                name: name, story: story, steps: try steps.map(Step.init(json:)),
                frameBytes: frameBytes, dialHz: dialHz, now: now
            )
        }
    }
}

extension RPMIMessage {
    /// The message as a JSON value without its `text`, for comparing with a vector.
    var comparable: JSONValue {
        json.removing(members: textMember)
    }
}
