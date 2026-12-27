// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-3 §8's silence on a session's link: the time since bytes last arrived, stopped while the
/// modem's last `quality` says it is receiving. Other events (`busy`, `queued`, a `quality`
/// saying `receiving` false) do not restart it; with no `quality` at all, nothing stops it.
public struct Silence: Sendable {
    /// RP-3 §8: 300 seconds of nothing end the session.
    public static let defaultQuiet: TimeInterval = 300

    private var since: TimeInterval
    private var receiving = false

    /// A session whose link has just come up, at `time` (seconds on an arbitrary clock).
    public init(at time: TimeInterval = 0) {
        self.since = time
    }

    /// One event from the adapter, observed at `time`.
    public mutating func heard(_ event: RPMIEvent, at time: TimeInterval) {
        switch event {
        case .received:
            since = time
        case .quality(let quality):
            guard let now = quality.receiving else { break }
            if now || receiving {
                // While it receives, and from the moment it stops, the count starts afresh.
                since = time
            }
            receiving = now
        default:
            break
        }
    }

    /// Whether the session has been silent for `quiet` (RP-3 §8).
    public func isOver(quiet: TimeInterval = Self.defaultQuiet, at time: TimeInterval) -> Bool {
        !receiving && time - since >= quiet
    }
}
