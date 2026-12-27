// SPDX-License-Identifier: MIT OR Apache-2.0

/// One host's connection to a station of a `LoopbackChannel`: the typed `ModemAdapter` for a host
/// that runs in the same process as its modem (docs/SPEC_NOTES.md, RP-4 §1).
///
/// The adapter closes the connection when RP-4 says it does (a `hello` with no version in common,
/// or a second host on a modem that is not shared, §3): `events` then ends.
public struct LoopbackConnection: ModemAdapter {
    private let channel: LoopbackChannel
    public let station: String
    public let host: String
    public let events: AsyncStream<RPMIEvent>

    init(channel: LoopbackChannel, station: String, host: String, events: AsyncStream<RPMIEvent>) {
        self.channel = channel
        self.station = station
        self.host = host
        self.events = events
    }

    public func submit(_ request: RPMIRequestMessage) async throws {
        guard await channel.isOpen(station: station, host: host) else { throw ModemHostError.closed }
        await channel.request(station: station, host: host, message: request.message)
    }

    /// A line as a host's connection would carry it, for a test of what an adapter answers to one
    /// that is not RPMI (RP-4 §2).
    public func submit(line: String) async throws {
        guard await channel.isOpen(station: station, host: host) else { throw ModemHostError.closed }
        await channel.request(station: station, host: host, line: line)
    }

    public func close() async {
        await channel.close(station: station, host: host)
    }
}
