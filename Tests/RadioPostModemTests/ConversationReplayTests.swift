// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostModem

/// RP-4 §1 to §7 against `rpmi-conversations.json`, the adapter's side: given the host lines of
/// each conversation, the loopback channel answers with the adapter lines, as the vectors say, on
/// each station's connection. Where the modem decides (how `received` splits the bytes, the time
/// between events) the vectors give the simulated modem's own figures. Messages compare as JSON
/// values; `text` need not match.
@Suite("RP-4 conversations, adapter side")
struct ConversationReplayTests {
    static let all: [RPMIVectors.Conversation] = (try? RPMIVectors.conversations()) ?? []

    @Test func theFileLoads() throws {
        let file = try RPMIVectors.load("rpmi-conversations")
        #expect(!Self.all.isEmpty)
        #expect(Self.all.map(\.name) == file["conversations"]?.arrayValue?.compactMap { $0["name"]?.stringValue })
    }

    @Test("a conversation is answered line for line", arguments: ConversationReplayTests.all)
    func adapterSide(_ conversation: RPMIVectors.Conversation) async throws {
        var replay = AdapterReplay(conversation: conversation)
        try await replay.run()
    }
}

/// Drives a loopback channel with a conversation's host lines and checks what it says against the
/// conversation's adapter lines, per connection.
private struct AdapterReplay {
    private struct Connection: Hashable {
        let station: String
        let host: String
    }

    let conversation: RPMIVectors.Conversation
    private let channel: LoopbackChannel
    /// What the channel said and the conversation has not yet accounted for.
    private var unread: [Connection: [JSONValue]] = [:]
    /// The code of the last `error` each connection was told.
    private var lastErrors: [Connection: String] = [:]
    private var logged = 0
    private var stepNumber = 0

    init(conversation: RPMIVectors.Conversation) {
        self.conversation = conversation
        let now = conversation.now
        channel = LoopbackChannel(keepsLog: true) { now }
    }

    private func fail(_ text: String) -> Comment {
        Comment(rawValue: "step \(stepNumber) of \(conversation.name): \(text)")
    }

    mutating func run() async throws {
        for (station, configuration) in conversation.configurations().sorted(by: { $0.key < $1.key }) {
            await channel.addStation(station, configuration: configuration)
        }
        var lastRequest: (op: String?, connection: Connection)?
        for (index, step) in conversation.steps.enumerated() {
            stepNumber = index + 1
            switch step {
            case .note:
                break
            case .opened(let station, let host):
                await channel.open(station: station, host: host)
                try await collect()
            case .closed(let station, let host):
                try await expectClosedOrClose(Connection(station: station, host: host), after: lastRequest)
            case .toAdapter(let station, let host, let message):
                try await collect()
                let connection = Connection(station: station, host: host)
                #expect(unread[connection, default: []].isEmpty, fail("the adapter said more than the vector"))
                await channel.request(station: station, host: host, message: RPMIMessage(members: message.objectValue ?? [:]))
                lastRequest = (message["op"]?.stringValue, connection)
                try await collect()
            case .toHost(let station, let host, let message):
                try await expect(message, on: Connection(station: station, host: host))
            }
        }
        try await collect()
        for (connection, said) in unread {
            #expect(said.isEmpty, fail("\(connection) was left with \(said.count) unexpected lines"))
        }
    }

    /// What the channel has said since: sorted into each connection's unread lines.
    private mutating func collect() async throws {
        let log = await channel.log
        for entry in log.dropFirst(logged) {
            if case .event(let station, let host, let message) = entry {
                unread[Connection(station: station, host: host), default: []].append(message.comparable)
            }
        }
        logged = log.count
    }

    private mutating func expect(_ message: JSONValue, on connection: Connection) async throws {
        try await collect()
        let wanted = message.removing(members: textMember)
        if unread[connection, default: []].isEmpty, isGiveUp(wanted) {
            // Nobody answers the call: the modem gives up on it (the vector's note says so).
            await channel.giveUp()
            try await collect()
        }
        guard let said = unread[connection]?.first else {
            Issue.record(fail("the adapter said nothing, the vector has \(wanted)"))
            return
        }
        unread[connection]?.removeFirst()
        if wanted["op"]?.stringValue == "error" { lastErrors[connection] = wanted["code"]?.stringValue }
        #expect(said == wanted, fail("on \(connection)"))
    }

    private func isGiveUp(_ message: JSONValue) -> Bool {
        message["op"]?.stringValue == "failed" && message["code"]?.stringValue == "timeout"
    }

    /// A `closed` step is the host leaving, unless the adapter closed the connection itself: after
    /// a `hello` it turned down with `unsupported-version` or `busy` (RP-4 §3).
    private mutating func expectClosedOrClose(
        _ connection: Connection, after request: (op: String?, connection: Connection)?
    ) async throws {
        try await collect()
        let adapterCloses = request?.op == "hello" && request?.connection == connection
            && ["unsupported-version", "busy"].contains(lastErrorCode(on: connection))
        let open = await channel.isOpen(station: connection.station, host: connection.host)
        if adapterCloses {
            #expect(!open, fail("the adapter closes a connection it turned away at `hello` (RP-4 §3)"))
        } else {
            #expect(open, fail("the host closes this connection"))
            #expect(unread[connection, default: []].isEmpty, fail("the adapter said more than the vector"))
            await channel.close(station: connection.station, host: connection.host)
            try await collect()
        }
    }

    private func lastErrorCode(on connection: Connection) -> String? {
        lastErrors[connection]
    }
}
