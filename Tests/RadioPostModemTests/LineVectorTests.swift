// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostModem

/// RP-4 §2, §4, §7 against `rpmi-lines.json`: an adapter that has said `hello` to a host with the
/// callsign KK4ODA, and has no links, reads each line and answers as the vector says. Messages
/// compare as JSON values; `text` need not match.
@Suite("RP-4 lines")
struct LineVectorTests {
    static let all: [RPMIVectors.LineCase] = (try? RPMIVectors.lineCases()) ?? []

    private static let station = "KK4ODA"
    private static let host = "client"

    /// The simulated modem the vectors use, at the start of every conversation.
    static var vectorCaps: RPMICaps {
        RPMICaps(bandwidths: [500, 2300], delivery: true, broadcast: true, busy: true)
    }

    @Test func theFileLoads() throws {
        let file = try RPMIVectors.load("rpmi-lines")
        #expect(file["format"]?.intValue == 1)
        #expect(Self.all.count == file["lines"]?.arrayValue?.count)
        #expect(Self.all.count >= 38)
    }

    @Test("a case with `unless` names a cap the vectors' modem lacks (RP-4 §4.4)")
    func unlessNamesACapItLacks() {
        let caps = Self.vectorCaps.json
        let named = Self.all.compactMap(\.unless)
        #expect(Set(named) == ["beacon", "heard"])
        #expect(named.allSatisfy { caps[$0] == nil })
    }

    @Test("a modem with the cap answers those requests itself (RP-4 §4.4)", arguments: LineVectorTests.all.filter { $0.unless != nil })
    func answersWithTheCap(_ vector: RPMIVectors.LineCase) async {
        var caps = Self.vectorCaps
        caps.beacon = true
        caps.heard = true
        let said = await Self.said(to: vector.line, caps: caps)
        #expect(!said.isEmpty)
        #expect(said.allSatisfy { $0["op"]?.stringValue != "error" })
    }

    @Test("a line is read, or answered with an error", arguments: LineVectorTests.all)
    func answers(_ vector: RPMIVectors.LineCase) async {
        let said = await Self.said(to: vector.line, caps: Self.vectorCaps)
        #expect(said == vector.answers.map { $0.removing(members: textMember) })
    }

    /// What a modem with these caps says to the line, after `hello` and `callsigns`.
    private static func said(to line: String, caps: RPMICaps) async -> [JSONValue] {
        let channel = LoopbackChannel(keepsLog: true)
        await channel.addStation(Self.station, configuration: LoopbackConfiguration(caps: caps, linkPrefix: "c"))
        await channel.open(station: Self.station, host: Self.host)
        await channel.request(station: Self.station, host: Self.host, message: RPMIRequestMessage(
            id: 1, request: .hello(lowest: 1, highest: 1, app: "test")
        ).message)
        await channel.request(station: Self.station, host: Self.host, message: RPMIRequestMessage(
            id: 2, request: .callsigns([Self.station])
        ).message)
        let before = await channel.log.count

        await channel.request(station: Self.station, host: Self.host, line: line)

        return await channel.log.dropFirst(before).compactMap { entry -> JSONValue? in
            if case .event(_, _, let message) = entry { message.comparable } else { nil }
        }
    }
}
