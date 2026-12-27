// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Synchronization

/// A reliable, ordered, two-way byte stream: what RP-4 §2's connection and §9.5's link both ride
/// on. A socket (`NetworkTransport`) or a pair of ends in one process (`InMemoryTransport`).
public protocol ByteTransport: Sendable {
    /// The bytes the other end sent, in order, in any pieces. The stream ends when it closes.
    var incoming: AsyncStream<Data> { get }
    /// Writes the bytes, after those written before; returns when the transport has taken them.
    func write(_ data: Data) async throws
    /// Closes both directions. The other end's `incoming` ends once it has read what was written.
    func close() async
}

public enum ByteTransportError: Error, Sendable, Hashable {
    case closed
}

/// One end of a pair of transports that are connected in memory: a stand-in for a socket in tests,
/// and for a host and an adapter that share a process.
public final class InMemoryTransport: ByteTransport {
    public let incoming: AsyncStream<Data>
    private let ownSink: AsyncStream<Data>.Continuation
    private let peerSink: AsyncStream<Data>.Continuation
    private let isClosed = Mutex(false)

    private init(incoming: AsyncStream<Data>, ownSink: AsyncStream<Data>.Continuation, peerSink: AsyncStream<Data>.Continuation) {
        self.incoming = incoming
        self.ownSink = ownSink
        self.peerSink = peerSink
    }

    /// Two ends: what one writes the other reads.
    public static func pair() -> (InMemoryTransport, InMemoryTransport) {
        let (firstIncoming, firstSink) = AsyncStream.makeStream(of: Data.self)
        let (secondIncoming, secondSink) = AsyncStream.makeStream(of: Data.self)
        return (
            InMemoryTransport(incoming: firstIncoming, ownSink: firstSink, peerSink: secondSink),
            InMemoryTransport(incoming: secondIncoming, ownSink: secondSink, peerSink: firstSink)
        )
    }

    public func write(_ data: Data) async throws {
        guard !isClosed.withLock({ $0 }) else { throw ByteTransportError.closed }
        peerSink.yield(data)
    }

    public func close() async {
        let wasClosed = isClosed.withLock { closed in
            defer { closed = true }
            return closed
        }
        guard !wasClosed else { return }
        peerSink.finish()
        ownSink.finish()
    }
}
