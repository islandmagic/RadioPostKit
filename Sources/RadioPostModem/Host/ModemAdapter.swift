// SPDX-License-Identifier: MIT OR Apache-2.0

/// One host's connection to an adapter (RP-4 §1, §2), as a typed Swift protocol: what a program
/// that carries its modem in the same process implements, because iOS cannot run a second process
/// (docs/SPEC_NOTES.md). The messages are RP-4's, so the same host drives an adapter built into the
/// app, a loopback channel, or an adapter across a socket (`JSONLinesAdapter`).
///
/// An adapter answers a request that has an `id` with `ok` or `error` carrying it, and tells the
/// host everything else as events (RP-4 §2, §5). The adapter MUST report each link it brings up
/// with `connected`, and each it loses with `disconnected` (§5).
public protocol ModemAdapter: Sendable {
    /// What the adapter says, in order: answers and events. The stream ends when the adapter
    /// closes the host's connection: the modem went away, or the host was turned away (§2.1, §3).
    var events: AsyncStream<RPMIEvent> { get }

    /// Hands the adapter a request. Its answer comes on `events`.
    ///
    /// - Throws: when the request cannot be handed over: the connection is closed.
    func submit(_ request: RPMIRequestMessage) async throws

    /// The host leaves: its callsigns, its call and its links go with it (RP-4 §1.1).
    func close() async
}
