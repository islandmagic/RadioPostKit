// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A `ModemAdapter` for an adapter in another process, spoken to in JSON Lines (RP-4 §2): over TCP
/// on the loopback interface (default port 8600) or a Unix domain socket, as macOS can reach one.
/// iOS has no second process, so an app there uses an adapter built into it instead.
///
/// A line it cannot read, and an event it does not know, are ignored: a host ignores what it does
/// not know, so that adapters can add it (RP-4 §2).
public final class JSONLinesAdapter: ModemAdapter {
    public let events: AsyncStream<RPMIEvent>
    private let transport: any ByteTransport
    private let reader: Task<Void, Never>

    public init(transport: any ByteTransport) {
        self.transport = transport
        let (events, sink) = AsyncStream.makeStream(of: RPMIEvent.self)
        self.events = events
        let incoming = transport.incoming
        self.reader = Task {
            var lines = RPMILineBuffer()
            for await bytes in incoming {
                for reading in lines.push(bytes) {
                    if case .line(let line) = reading, let event = Self.event(of: line) {
                        sink.yield(event)
                    }
                }
            }
            sink.finish()
        }
    }

    deinit {
        reader.cancel()
    }

    private static func event(of line: String) -> RPMIEvent? {
        guard case .success(let message) = RPMIWire.parse(line: line) else { return nil }
        return try? RPMIEvent(message: message)
    }

    public func submit(_ request: RPMIRequestMessage) async throws {
        try await transport.write(Data((RPMIWire.line(of: request) + "\n").utf8))
    }

    public func close() async {
        await transport.close()
    }
}
