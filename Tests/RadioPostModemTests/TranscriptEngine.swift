// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostModem
import RadioPostVectors

/// A session engine that plays one side of a recorded session (vectors/session-01.json): it writes
/// its side's transmissions, each when the other side's before it has arrived whole, and checks
/// that the bytes it is given are the other side's, whatever pieces they came in. It stands in for
/// `CallerEngine` and `CalledEngine`, which replay these same bytes in `RadioPostKitTests`, so
/// that the carrier is tested on RP-4's side alone.
struct TranscriptEngine: LinkEngine {
    enum Side: String, Sendable {
        case client, gateway
    }

    struct Turn: Sendable {
        let side: Side
        let bytes: Data
    }

    /// The number of each transmission the engine has taken whole, in order.
    typealias Event = Int

    let side: Side
    private let turns: [Turn]
    private var next = 0
    private var held = Data()
    private var due: [Data] = []
    /// Whether every byte given matched the recording.
    private(set) var matched = true
    private(set) var lost = false

    init(side: Side, turns: [Turn]) {
        self.side = side
        self.turns = turns
    }

    static func session(_ name: String, side: Side) throws -> TranscriptEngine {
        let file = try RPMIVectors.load(name)
        guard let transmissions = file["transmissions"]?.arrayValue else { throw VectorError.badShape("\(name): no transmissions") }
        let turns = try transmissions.map { entry -> Turn in
            guard let from = entry["from"]?.stringValue.flatMap(Side.init(rawValue:)),
                  let hex = entry["bytes_hex"]?.stringValue, let bytes = Data(hexString: hex)
            else { throw VectorError.badShape("\(name): a transmission") }
            return Turn(side: from, bytes: bytes)
        }
        return TranscriptEngine(side: side, turns: turns)
    }

    mutating func opening() throws -> Data? {
        guard side == .client else { return nil }
        defer { next = 1 }
        return turns[0].bytes
    }

    mutating func receive(_ bytes: Data) -> [Int] {
        held.append(bytes)
        var taken: [Int] = []
        while next < turns.count, turns[next].side != side, held.count >= turns[next].bytes.count {
            let turn = turns[next]
            matched = matched && held.prefix(turn.bytes.count) == turn.bytes
            held.removeFirst(turn.bytes.count)
            taken.append(next + 1)
            next += 1
            if next < turns.count, turns[next].side == side {
                due.append(turns[next].bytes)
                next += 1
            }
        }
        return taken
    }

    mutating func transmit() -> Data? {
        due.isEmpty ? nil : due.removeFirst()
    }

    var isOver: Bool {
        next >= turns.count && due.isEmpty
    }

    mutating func linkLost() -> [Int] {
        lost = true
        return []
    }
}

private extension Data {
    mutating func removeFirst(_ count: Int) {
        self = Data(dropFirst(count))
    }
}
