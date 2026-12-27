// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// How a link crosses the network (RP-4 §9.5).
public enum TCPSecurity: Sendable, Hashable {
    /// Plain TCP: the operator's choice for an amateur mesh network, which is on the air, and
    /// nothing on the air is encrypted (RP-0 §5). Never the fallback for want of a certificate.
    case plain
    /// TLS 1.2 or later; the caller checks the certificate by the usual roots of the web.
    case system
    /// TLS 1.2 or later; the caller checks the certificate by its SHA-256 fingerprint (the leaf
    /// certificate's DER), which the two operators exchange.
    case pinned(sha256: Data)
}

/// Why a call could not reach the adapter it called (RP-4 §9.5: `failed` `refused`).
public struct TCPConnectError: Error, Sendable, Hashable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// Connections taken on a port.
public protocol TCPListening: Sendable {
    /// The port taken (a request for port 0 picks a free one).
    var port: UInt16 { get }
    /// Each connection as it arrives; the stream ends when the listener stops.
    var connections: AsyncStream<any ByteTransport> { get }
    func stop() async
}

/// The network a TCP adapter calls and listens on: the system's (`NetworkFramework`), or a
/// stand-in in one process (`InMemoryNetwork`).
public protocol TCPNetwork: Sendable {
    /// Connects to `remote` and returns the open stream.
    ///
    /// - Throws: `TCPConnectError` when the connection is refused or cannot be made.
    func connect(to remote: RPTCPRemote, security: TCPSecurity) async throws -> any ByteTransport

    /// Takes calls on `port`. With TLS (`security` other than `.plain`), `identity` is required;
    /// without it the call throws rather than serving plain TCP (RP-4 §9.5).
    func listen(port: UInt16, security: TCPSecurity, identity: TLSServerIdentity?) async throws -> any TCPListening
}

/// A network in one process: listeners by port on any host name. Calls and listeners find each
/// other through it, and no socket is opened.
public actor InMemoryNetwork: TCPNetwork {
    private struct Listener: TCPListening {
        let port: UInt16
        let connections: AsyncStream<any ByteTransport>
        let sink: AsyncStream<any ByteTransport>.Continuation
        let network: InMemoryNetwork

        func stop() async {
            sink.finish()
            await network.release(port: port)
        }
    }

    private var listeners: [UInt16: AsyncStream<any ByteTransport>.Continuation] = [:]
    private var nextFreePort: UInt16 = 49_152

    public init() {}

    public func connect(to remote: RPTCPRemote, security: TCPSecurity) async throws -> any ByteTransport {
        guard let sink = listeners[remote.port] else {
            throw TCPConnectError(text: "connection refused: nobody listens on \(remote.host):\(remote.port)")
        }
        let (caller, called) = InMemoryTransport.pair()
        sink.yield(called)
        return caller
    }

    public func listen(port: UInt16, security: TCPSecurity, identity: TLSServerIdentity?) async throws -> any TCPListening {
        // In-process: TLS and certificates do not apply; the pair is the same either way.
        _ = security
        _ = identity
        let taken: UInt16
        if port == 0 {
            while listeners[nextFreePort] != nil { nextFreePort += 1 }
            taken = nextFreePort
        } else {
            taken = port
        }
        guard listeners[taken] == nil else { throw TCPConnectError(text: "port \(taken) is in use") }
        let (connections, sink) = AsyncStream.makeStream(of: (any ByteTransport).self)
        listeners[taken] = sink
        return Listener(port: taken, connections: connections, sink: sink, network: self)
    }

    private func release(port: UInt16) {
        listeners[port] = nil
    }
}
