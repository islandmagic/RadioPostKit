// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// What a session engine offers the link it rides on: RP-3's engines, seen from RP-4. RP-3 §1
/// needs a reliable, ordered, two-way byte stream; a `Carrier` supplies one from an RPMI link.
public protocol LinkEngine: Sendable {
    /// What the engine reports to the program.
    associatedtype Event: Sendable

    /// The first transmission, when this side speaks first (the caller's `HELLO`, RP-3 §5.1).
    mutating func opening() throws -> Data?
    /// Bytes the link delivered, in any pieces.
    mutating func receive(_ bytes: Data) -> [Event]
    /// The next transmission, when one is due.
    mutating func transmit() -> Data?
    /// Whether the session is over: the caller hangs up (RP-3 §8).
    var isOver: Bool { get }
    /// The link is gone: what the engine held in part (RP-3 §7).
    mutating func linkLost() -> [Event]
}

extension CallerEngine: LinkEngine {
    public mutating func opening() throws -> Data? {
        try hello()
    }

    public mutating func linkLost() -> [SessionEvent] {
        linkBroken()
    }
}

extension ApplicantEngine: LinkEngine {
    public mutating func opening() throws -> Data? {
        try apply()
    }

    /// It has one transmission, and answers nothing.
    public mutating func transmit() -> Data? {
        nil
    }

    public mutating func linkLost() -> [ApplicantEvent] {
        linkBroken()
    }
}

extension CalledEngine: LinkEngine {
    public mutating func opening() throws -> Data? {
        nil
    }

    public mutating func linkLost() -> [SessionEvent] {
        linkClosed()
    }
}
