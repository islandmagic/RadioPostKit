// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation
import Network
import Security
import Synchronization

/// A TLS server's certificate and key, which the operator supplies. A `SecIdentity` is immutable
/// once made, and safe to share between threads.
public struct TLSServerIdentity: @unchecked Sendable {
    let identity: SecIdentity

    public init(_ identity: SecIdentity) {
        self.identity = identity
    }
}

/// A `ByteTransport` over a Network.framework connection.
public final class NetworkTransport: ByteTransport {
    /// The most bytes one read takes.
    private static let readLimit = 64 * 1024

    public let incoming: AsyncStream<Data>
    private let connection: NWConnection
    private let sink: AsyncStream<Data>.Continuation

    /// Wraps a connection that is ready: it is read from now on.
    init(readyConnection connection: NWConnection) {
        self.connection = connection
        let (incoming, sink) = AsyncStream.makeStream(of: Data.self)
        self.incoming = incoming
        self.sink = sink
        sink.onTermination = { [connection] _ in connection.cancel() }
        connection.stateUpdateHandler = { [sink] state in
            switch state {
            case .failed, .cancelled: sink.finish()
            default: break
            }
        }
        Self.read(from: connection, into: sink)
    }

    private static func read(from connection: NWConnection, into sink: AsyncStream<Data>.Continuation) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: readLimit) { data, _, isComplete, error in
            if let data, !data.isEmpty { sink.yield(data) }
            if isComplete || error != nil {
                sink.finish()
            } else {
                read(from: connection, into: sink)
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    public func close() async {
        sink.finish()
        connection.cancel()
    }

    // MARK: - Connecting

    /// Connects to a host and port, over plain TCP or TLS.
    ///
    /// - Throws: `TCPConnectError` when the connection is refused or cannot be made.
    public static func connect(host: String, port: UInt16, security: TCPSecurity) async throws -> NetworkTransport {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw TCPConnectError(text: "no port") }
        return try await open(NWConnection(
            host: NWEndpoint.Host(host), port: port, using: parameters(for: security)
        ))
    }

    /// Connects to an adapter's Unix domain socket (RP-4 §2).
    public static func connect(unixPath: String) async throws -> NetworkTransport {
        try await open(NWConnection(to: .unix(path: unixPath), using: .tcp))
    }

    private static func open(_ connection: NWConnection) async throws -> NetworkTransport {
        let ready: Void = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let settled = Mutex(false)
                connection.stateUpdateHandler = { state in
                    let outcome: Result<Void, any Error>?
                    switch state {
                    case .ready: outcome = .success(())
                    case .failed(let error): outcome = .failure(TCPConnectError(text: "\(error)"))
                    case .waiting(let error): outcome = .failure(TCPConnectError(text: "\(error)"))
                    case .cancelled: outcome = .failure(CancellationError())
                    default: outcome = nil
                    }
                    guard let outcome, !settled.withLock({ let was = $0; $0 = true; return was }) else { return }
                    continuation.resume(with: outcome)
                }
                connection.start(queue: .global())
            }
        } onCancel: {
            connection.cancel()
        }
        _ = ready
        return NetworkTransport(readyConnection: connection)
    }

    // MARK: - Security

    private static func parameters(for security: TCPSecurity) -> NWParameters {
        switch security {
        case .plain:
            return .tcp
        case .system:
            return NWParameters(tls: tlsOptions(), tcp: NWProtocolTCP.Options())
        case .pinned(let fingerprint):
            let options = tlsOptions()
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, complete in
                complete(Self.leafFingerprint(of: trust) == fingerprint)
            }, .global())
            return NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        }
    }

    /// RP-4 §9.5: TLS version 1.2 or later.
    private static func tlsOptions() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        return options
    }

    /// SHA-256 of the leaf certificate's DER, as the two operators exchange it (RP-4 §9.5).
    static func leafFingerprint(of trust: sec_trust_t) -> Data? {
        let reference = sec_trust_copy_ref(trust).takeRetainedValue()
        guard let chain = SecTrustCopyCertificateChain(reference) as? [SecCertificate], let leaf = chain.first else {
            return nil
        }
        return Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
    }
}

/// Listens on a TCP port (RP-4 §9.5), taking each connection as a `ByteTransport`.
final class NetworkListening: TCPListening {
    let port: UInt16
    let connections: AsyncStream<any ByteTransport>
    private let listener: NWListener
    private let sink: AsyncStream<any ByteTransport>.Continuation

    private init(listener: NWListener, port: UInt16, connections: AsyncStream<any ByteTransport>, sink: AsyncStream<any ByteTransport>.Continuation) {
        self.listener = listener
        self.port = port
        self.connections = connections
        self.sink = sink
    }

    /// Takes `port` on every interface, or one when `interface` is given (the loopback, for a test).
    /// Plain TCP is only for `security` `.plain`; a TLS listen needs `identity` and never falls
    /// back to plain for want of a certificate (RP-4 §9.5).
    static func listen(
        port: UInt16,
        interface: NWInterface.InterfaceType? = nil,
        security: TCPSecurity = .plain,
        identity: TLSServerIdentity? = nil
    ) async throws -> NetworkListening {
        let parameters: NWParameters
        switch security {
        case .plain:
            parameters = .tcp
        case .system, .pinned:
            guard let identity else {
                throw TCPConnectError(text: "TLS listen needs a certificate")
            }
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_local_identity(options.securityProtocolOptions, sec_identity_create(identity.identity)!)
            parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        }
        if let interface { parameters.requiredInterfaceType = interface }
        guard let wanted = port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: port) else {
            throw TCPConnectError(text: "no port")
        }
        let listener = try NWListener(using: parameters, on: wanted)
        let (connections, sink) = AsyncStream.makeStream(of: (any ByteTransport).self)
        let taken: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = Mutex(false)
            listener.stateUpdateHandler = { state in
                let outcome: Result<UInt16, any Error>?
                switch state {
                case .ready: outcome = .success(listener.port?.rawValue ?? port)
                case .failed(let error): outcome = .failure(TCPConnectError(text: "\(error)"))
                case .cancelled: outcome = .failure(CancellationError())
                default: outcome = nil
                }
                guard let outcome, !settled.withLock({ let was = $0; $0 = true; return was }) else { return }
                continuation.resume(with: outcome)
            }
            listener.newConnectionHandler = { connection in
                connection.stateUpdateHandler = { [sink] state in
                    switch state {
                    case .ready:
                        connection.stateUpdateHandler = nil
                        sink.yield(NetworkTransport(readyConnection: connection))
                    case .failed, .cancelled:
                        connection.stateUpdateHandler = nil
                    default:
                        break
                    }
                }
                connection.start(queue: .global())
            }
            listener.start(queue: .global())
        }
        return NetworkListening(listener: listener, port: taken, connections: connections, sink: sink)
    }

    func stop() async {
        listener.cancel()
        sink.finish()
    }
}

/// The system's network: Network.framework, plain TCP or TLS (RP-4 §9.5).
public struct NetworkFramework: TCPNetwork {
    /// The interface a listener is limited to; nil takes every one. A test limits it to the loopback.
    public var interface: NWInterface.InterfaceType?

    public init(interface: NWInterface.InterfaceType? = nil) {
        self.interface = interface
    }

    public func connect(to remote: RPTCPRemote, security: TCPSecurity) async throws -> any ByteTransport {
        try await NetworkTransport.connect(host: remote.host, port: remote.port, security: security)
    }

    public func listen(port: UInt16, security: TCPSecurity, identity: TLSServerIdentity?) async throws -> any TCPListening {
        try await NetworkListening.listen(port: port, interface: interface, security: security, identity: identity)
    }
}
