// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-7 §3.6: the sender's side of mail queued at a cut-off gateway. A message a cut-off gateway
/// receipts is queued, not sent; the client keeps it, offers it again and tells the sender.
public enum QueuedMail {
    /// RP-7 §3.6: thirty days.
    public static let dropAfter: UInt64 = 30 * 24 * 60 * 60

    /// How the client shows a queued message (RP-7 §3.6).
    public enum View: Sendable, Hashable {
        /// Receipted by a cut-off gateway; the post office has not seen it.
        case queued
        /// Listed `complete` or declined `already-have` by a gateway that is online.
        case sent
        /// Queued for 30 days: the sender is told it may have been dropped unsent.
        case mayHaveBeenDropped
    }

    /// Whether a queued message is offered again to `calling` (RP-7 §3.6): always, unless that
    /// gateway said `online` false the last time the client called it and the message was queued
    /// less than 30 days ago.
    ///
    /// - Parameter cutOffWhenLastCalled: by gateway callsign, whether its `WELCOME` said `online`
    ///   false at the last call. A gateway never called is absent.
    public static func shouldOffer(
        queuedAt: UInt64,
        calling: String,
        cutOffWhenLastCalled: [String: Bool],
        now: UInt64
    ) -> Bool {
        let wasCutOff = cutOffWhenLastCalled[calling] == true
        return !(wasCutOff && !hasBeenQueuedLongEnough(queuedAt: queuedAt, now: now))
    }

    /// How a queued message shows (RP-7 §3.6).
    public static func view(queuedAt: UInt64, confirmed: Bool, now: UInt64) -> View {
        if confirmed { return .sent }
        return hasBeenQueuedLongEnough(queuedAt: queuedAt, now: now) ? .mayHaveBeenDropped : .queued
    }

    private static func hasBeenQueuedLongEnough(queuedAt: UInt64, now: UInt64) -> Bool {
        now >= queuedAt && now - queuedAt >= dropAfter
    }
}
