// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Network
import Testing
import RadioPostModem

/// RP-4 §2: a host that speaks JSON Lines to an adapter in another process, here a loopback
/// channel behind an in-memory pipe. And RP-4 §9.5 over real sockets.
@Suite("RP-4 transports")
struct TransportTests {
    /// Reads the host's lines off `transport` into the loopback connection, and writes its events
    /// back as lines: what an adapter process does at the other end of a socket.
    private func serve(_ connection: LoopbackConnection, on transport: any ByteTransport) -> Task<Void, Never> {
        let incoming = transport.incoming
        let events = connection.events
        let writer = Task {
            for await event in events {
                try? await transport.write(Data((RPMIWire.line(of: event) + "\n").utf8))
            }
            await transport.close()
        }
        return Task {
            var lines = RPMILineBuffer()
            for await bytes in incoming {
                for reading in lines.push(bytes) {
                    if case .line(let line) = reading { try? await connection.submit(line: line) }
                }
            }
            writer.cancel()
        }
    }

    @Test("a host drives an adapter across JSON Lines, and carries its link", .timeLimit(.minutes(1)))
    func jsonLines() async throws {
        let channel = LoopbackChannel()
        let caps = RPMICaps(bandwidths: [500], delivery: true)
        await channel.addStation("KK4ODA", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "c"))
        await channel.addStation("N1CALL-10", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "g"))
        let (hostEnd, adapterEnd) = InMemoryTransport.pair()
        let clientConnection = try #require(await channel.attach(station: "KK4ODA", host: "client"))
        let server = serve(clientConnection, on: adapterEnd)
        let host = ModemHost(adapter: JSONLinesAdapter(transport: hostEnd))
        let hello = try await host.hello(app: "test")
        #expect(hello.caps.bandwidths == [500])
        try await host.setCallsigns(["KK4ODA"])
        let status = try await host.status()
        #expect(status == RPMIStatus(listening: false, callsigns: ["KK4ODA"], busy: false, links: []))
        await #expect(throws: ModemHostError.adapter(code: .notConnected, text: "no such link of this host's")) {
            try await host.disconnect(link: "c1")
        }
        await host.close()
        server.cancel()
    }

    @Test("lines the host cannot read, and events it does not know, are ignored (RP-4 §2)", .timeLimit(.minutes(1)))
    func ignoresWhatItDoesNotKnow() async throws {
        let (hostEnd, adapterEnd) = InMemoryTransport.pair()
        let adapter = JSONLinesAdapter(transport: hostEnd)
        var events = adapter.events.makeAsyncIterator()
        try await adapterEnd.write(Data("not json\n{\"op\":\"flux-capacitor\"}\n{\"op\":\"busy\",\"busy\":true,\"new\":1}\n".utf8))
        #expect(await events.next() == .unknown(op: "flux-capacitor"))
        #expect(await events.next() == .busy(true))
        await adapterEnd.close()
        #expect(await events.next() == nil)
    }

    @Test("two TCP adapters carry a link over real sockets on the loopback interface", .timeLimit(.minutes(1)))
    func sockets() async throws {
        let network = NetworkFramework(interface: .loopback)
        let gateway = TCPModemAdapter(configuration: TCPModemConfiguration(network: network, port: 0))
        let client = TCPModemAdapter(configuration: TCPModemConfiguration(network: network))
        let gatewayHost = ModemHost(adapter: gateway)
        let clientHost = ModemHost(adapter: client)
        try await gatewayHost.hello(app: "test")
        try await gatewayHost.setCallsigns(["N1CALL-10"])
        try await gatewayHost.listen(true)
        let port = try #require(await gateway.listeningPort)
        try await clientHost.hello(app: "test")
        try await clientHost.setCallsigns(["KK4ODA"])
        let link = try await clientHost.connect(remote: "N1CALL-10@127.0.0.1:\(port)")
        #expect(link.remote == "N1CALL-10")
        let request = Data((0..<4_096).map { UInt8($0 % 251) })
        try await clientHost.send(link: link.link, data: request)
        var received = Data()
        for await event in gatewayHost.events {
            if case .received(_, let data) = event { received.append(data) }
            if received.count >= request.count { break }
        }
        #expect(received == request)
        await clientHost.close()
        await gatewayHost.close()
    }
}
