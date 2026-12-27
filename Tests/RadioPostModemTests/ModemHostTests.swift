// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostModem

/// RP-4 §2 to §5: a host over the typed `ModemAdapter` of a loopback channel: requests answered by
/// `id`, events handed on, and RP-3's session carried over a link.
@Suite("RP-4 host")
struct ModemHostTests {
    private static var caps: RPMICaps {
        RPMICaps(bandwidths: [500, 2300], delivery: true, broadcast: true, busy: true, dial: true, scan: true, callSeconds: true, tone: true, via: 1, heard: true, beacon: true, position: true)
    }

    /// The channel's clock, in Unix seconds.
    private static let now = 1_795_213_320

    /// A channel with a client station, KK4ODA, and a gateway station, N1CALL-10.
    private func channel(shared: Bool = false) async -> LoopbackChannel {
        let channel = LoopbackChannel(now: { Self.now })
        var caps = Self.caps
        caps.shared = shared
        await channel.addStation("KK4ODA", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "c", dialHz: 7_101_000))
        await channel.addStation("N1CALL-10", configuration: LoopbackConfiguration(caps: caps, linkPrefix: "g", dialHz: 7_101_000))
        return channel
    }

    private func host(_ channel: LoopbackChannel, station: String, name: String = "host") async throws -> ModemHost {
        let connection = try #require(await channel.attach(station: station, host: name))
        return ModemHost(adapter: connection)
    }

    @Test("hello, callsigns, listen, status, dial and tune are answered by id (RP-4 §3, §4)", .timeLimit(.minutes(1)))
    func requests() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        let hello = try await host.hello(app: "RadioPost client 0.1.0")
        #expect(hello.version == 1)
        #expect(hello.modem == LoopbackConfiguration.defaultModem)
        #expect(hello.caps.bandwidths == [500, 2300])
        try await host.setCallsigns(["KK4ODA"])
        try await host.listen(true)
        let status = try await host.status()
        #expect(status == RPMIStatus(
            listening: true, callsigns: ["KK4ODA"], busy: false, links: [], dialHz: 7_101_000
        ))
        #expect(try await host.dial() == 7_101_000)
        try await host.tune(dialHz: 3_590_000)
        #expect(try await host.dial() == 3_590_000)
        let scan = try await host.scan(dials: [3_590_000, 7_101_000])
        #expect(scan == RPMIScan(dials: [3_590_000, 7_101_000], scanSeconds: 10))
        #expect(try await host.status().scanning == [3_590_000, 7_101_000])
        try await host.scan(dials: [], stay: true)
        #expect(try await host.status().scanning == nil)
        try await host.tone(seconds: 0)
        await host.close()
    }

    @Test("an `error` answer is thrown with its code (RP-4 §7)", .timeLimit(.minutes(1)))
    func errors() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        try await host.hello(app: "test")
        await #expect(throws: ModemHostError.adapter(code: .refused, text: "no callsigns yet")) {
            try await host.listen(true)
        }
        try await host.setCallsigns(["KK4ODA"])
        do {
            _ = try await host.connect(remote: "N1CALL-10", as: "W1AW")
            Issue.record("a callsign that is not the host's")
        } catch let error as ModemHostError {
            #expect(error == .adapter(code: .notAuthorized, text: "W1AW is not this host's"))
        }
    }

    @Test("a call nobody answers fails `timeout` when the modem gives up (RP-4 §5)", .timeLimit(.minutes(1)))
    func unansweredCall() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        try await host.hello(app: "test")
        try await host.setCallsigns(["KK4ODA"])
        let call = Task { try await host.connect(remote: "N9ZZZ") }
        while !(await channel.hasCalls) { await Task.yield() }
        await channel.giveUp()
        do {
            _ = try await call.value
            Issue.record("no link")
        } catch let error as ModemHostError {
            #expect(error == .callFailed(RPMIFailure(code: .timeout, text: "no answer", heard: false)))
        }
    }

    @Test("a beacon goes, and the stations heard are listed (RP-4 §4.4)", .timeLimit(.minutes(1)))
    func beaconAndStations() async throws {
        let channel = await channel()
        let client = try await host(channel, station: "KK4ODA")
        try await client.hello(app: "client")
        try await client.setCallsigns(["KK4ODA"])
        let gateway = try await host(channel, station: "N1CALL-10")
        try await gateway.hello(app: "gateway")
        #expect(try await gateway.stations().isEmpty)

        // The antimeridian and the pole are in the last square (RP-4 §4.4).
        let position = try #require(RPMIPosition(latitude: 90, longitude: 180, precision: .grid6))
        try await client.beacon(RPMIBeacon(ref: "k1", position: position))

        let heard = try #require(try await gateway.stations().first)
        #expect(heard.callsign == "KK4ODA" && heard.kind == .beacon && heard.answers == false)
        #expect(heard.at == Self.now && heard.dialHz == 7_101_000)
        #expect(heard.position?.grid == "RR99xx")
        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == .beaconSent(RPMIBeaconSent(ref: "k1", sent: true, dialHz: 7_101_000)))
    }

    @Test("a call through more digipeaters than the modem takes is refused, never sent direct (RP-4 §4)", .timeLimit(.minutes(1)))
    func digipeaters() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        try await host.hello(app: "test")
        try await host.setCallsigns(["KK4ODA"])
        do {
            _ = try await host.connect(remote: "N9ZZZ", via: ["N1DIG", "N2DIG"])
            Issue.record("the modem takes one digipeater")
        } catch ModemHostError.adapter(let code, _) {
            #expect(code == .unsupported)
        }
        #expect(await !channel.hasCalls)
        let call = Task { try await host.connect(remote: "N9ZZZ", via: ["N1DIG"]) }
        while !(await channel.hasCalls) { await Task.yield() }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
    }

    @Test("cancelling a call aborts it (RP-4 §4 `abort`, §5 `failed`)", .timeLimit(.minutes(1)))
    func cancelledCall() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        try await host.hello(app: "test")
        try await host.setCallsigns(["KK4ODA"])
        let call = Task { try await host.connect(remote: "N9ZZZ") }
        while !(await channel.hasCalls) { await Task.yield() }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        while await channel.hasCalls { await Task.yield() }
        #expect(await !channel.hasCalls, "the adapter dropped the call the host aborted")
    }

    @Test("an adapter that closes the host's connection ends its requests and its events (RP-4 §2.1, §3)", .timeLimit(.minutes(1)))
    func closedByAdapter() async throws {
        let channel = await channel()
        let first = try await host(channel, station: "KK4ODA", name: "first")
        try await first.hello(app: "one")
        let second = try await host(channel, station: "KK4ODA", name: "second")
        do {
            try await second.hello(app: "two")
            Issue.record("a modem that is not shared serves one host")
        } catch let error as ModemHostError {
            #expect(error == .adapter(code: .busy, text: "another program has this modem"))
        }
        for await _ in second.events {}
        await #expect(throws: ModemHostError.closed) { try await second.listen(true) }
    }

    @Test("session-01 over RPMI, both hosts at once: each carries its side of the recording", .timeLimit(.minutes(1)))
    func session01() async throws {
        let channel = await channel()
        let gateway = try await host(channel, station: "N1CALL-10", name: "gateway")
        try await gateway.hello(app: "RadioPost gateway 0.1.0")
        try await gateway.setCallsigns(["N1CALL-10"])
        try await gateway.listen(true)
        let client = try await host(channel, station: "KK4ODA", name: "client")
        try await client.hello(app: "RadioPost client 0.1.0")
        try await client.setCallsigns(["KK4ODA"])

        let answered = Task {
            try await gateway.carry(Carrier(engine: try TranscriptEngine.session("session-01", side: .gateway)))
        }
        let link = try await client.connect(remote: "N1CALL-10", bandwidth: 2300)
        #expect(link.link == "c1" && link.direction == .outgoing && link.bandwidth == 2300)
        let called = try await client.carry(Carrier(engine: try TranscriptEngine.session("session-01", side: .client)))
        let answer = try await answered.value

        #expect(called.ending == .disconnected(.local) && called.engine.matched)
        #expect(answer.ending == .disconnected(.remote) && answer.engine.matched)
    }

    @Test("a second carry on one host is refused: its events have one reader", .timeLimit(.minutes(1)))
    func carryingTwice() async throws {
        let channel = await channel()
        let host = try await host(channel, station: "KK4ODA")
        let first = Task { try await host.carry(Carrier(engine: try TranscriptEngine.session("session-01", side: .client))) }
        while !(await host.isCarrying) { await Task.yield() }
        await #expect(throws: ModemHostError.alreadyCarrying) {
            try await host.carry(Carrier(engine: try TranscriptEngine.session("session-01", side: .client)))
        }
        first.cancel()
        let carrier = try await first.value
        #expect(carrier.link == nil, "no link came up before the host gave up")
    }
}
