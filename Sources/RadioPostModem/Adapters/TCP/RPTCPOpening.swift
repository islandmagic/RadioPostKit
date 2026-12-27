// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The opening lines two TCP adapters agree a link with, before any of the hosts' bytes (RP-4 §9.5,
/// the normative part of §9): one line each, ASCII ended by LF.
///
/// | From | Line |
/// |---|---|
/// | The caller | `RPTCP 1 <as> <called>` |
/// | The adapter called | `OK <callsign>` or `NO <code>` |
public enum RPTCPOpening {
    public static let protocolName = "RPTCP"
    public static let version = 1
    /// The adapter's port (RP-4 §9.5).
    public static let defaultPort: UInt16 = 8774
    /// A line longer than this, or one that does not read as §9.5 says, ends the connection.
    public static let maximumLineBytes = 200
    /// How long a line may take to come, in seconds, before the call fails `timeout`.
    public static let timeoutSeconds = 30
    /// `<called>` when the caller's `remote` named only an address.
    public static let anyStation = "*"

    private static let positiveAnswer = "OK"
    private static let negativeAnswer = "NO"
    private static let lineFeed = Data("\n".utf8)

    /// What the caller's line says.
    public struct Call: Sendable, Hashable {
        /// The callsign the caller calls as.
        public var caller: String
        /// The callsign called, or `*`.
        public var called: String

        public init(caller: String, called: String) {
            self.caller = caller
            self.called = called
        }
    }

    /// What the adapter called answers.
    public enum Answer: Sendable, Hashable {
        /// The link is up; the callsign of the host that holds it.
        case accepted(callsign: String)
        /// No link: `refused` (no host, not listening, or not its callsign) or `busy`.
        case declined(code: RPMIErrorCode)
    }

    // MARK: - Writing

    public static func line(for call: Call) -> Data {
        Data("\(protocolName) \(version) \(call.caller) \(call.called)".utf8) + lineFeed
    }

    public static func line(for answer: Answer) -> Data {
        switch answer {
        case .accepted(let callsign): Data("\(positiveAnswer) \(callsign)".utf8) + lineFeed
        case .declined(let code): Data("\(negativeAnswer) \(code.rawValue)".utf8) + lineFeed
        }
    }

    // MARK: - Reading

    /// A callsign, or the code of a refusal, is one word of printable ASCII.
    private static func isWord(_ text: Substring) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    /// The caller's line without its LF; nil when it does not read as §9.5 says.
    public static func readCall(_ line: String) -> Call? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 4, words[0] == protocolName, words[1] == Substring(String(version)),
              words[2...].allSatisfy(isWord)
        else { return nil }
        return Call(caller: String(words[2]), called: String(words[3]))
    }

    /// The answer's line without its LF; nil when it does not read as §9.5 says.
    public static func readAnswer(_ line: String) -> Answer? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2, words.allSatisfy(isWord) else { return nil }
        switch words[0] {
        case Substring(positiveAnswer): return .accepted(callsign: String(words[1]))
        case Substring(negativeAnswer): return .declined(code: RPMIErrorCode(rawValue: String(words[1])))
        default: return nil
        }
    }
}

/// Reads the one opening line off the front of a stream, and hands back what follows it: the
/// hosts' own bytes (RP-4 §9.5).
public struct RPTCPOpeningReader: Sendable {
    public enum Result: Sendable, Hashable {
        /// The line without its LF, and the bytes after it.
        case line(String, rest: Data)
        /// A line longer than 200 bytes, or one that is not ASCII: the connection ends.
        case refused
    }

    private static let lineFeed = UInt8(ascii: "\n")
    private var held = Data()

    public init() {}

    /// Bytes from the stream; the result once the line is complete or can never be.
    public mutating func push(_ bytes: Data) -> Result? {
        held.append(bytes)
        guard let end = held.firstIndex(of: Self.lineFeed) else {
            return held.count > RPTCPOpening.maximumLineBytes ? .refused : nil
        }
        let body = held[held.startIndex..<end]
        let rest = Data(held[held.index(after: end)...])
        guard body.count <= RPTCPOpening.maximumLineBytes, body.allSatisfy({ $0 < 0x80 }),
              let line = String(data: body, encoding: .ascii)
        else { return .refused }
        return .line(line, rest: rest)
    }
}

/// Where a call goes: `CALLSIGN@host:port`, or `host:port` (whoever answers there) (RP-4 §9.5).
public struct RPTCPRemote: Sendable, Hashable {
    /// The callsign called; nil when `remote` named only an address, and `*` is sent.
    public var callsign: String?
    public var host: String
    public var port: UInt16

    public init(callsign: String?, host: String, port: UInt16) {
        self.callsign = callsign
        self.host = host
        self.port = port
    }

    /// The callsign for `<called>`: the callsign, or `*`.
    public var called: String {
        callsign ?? RPTCPOpening.anyStation
    }

    /// Reads `remote`. A name is the adapter operator's to map to one of these (`names`), once.
    /// A name mapped to bare `host:port` calls the name itself as the callsign (RP-4 §9.5).
    public init?(_ remote: String, names: [String: String] = [:]) {
        if let mapped = names[remote] {
            guard let parsed = Self.parse(mapped) else { return nil }
            if parsed.callsign == nil {
                self = RPTCPRemote(callsign: remote, host: parsed.host, port: parsed.port)
            } else {
                self = parsed
            }
            return
        }
        guard let parsed = Self.parse(remote) else { return nil }
        self = parsed
    }

    private static func parse(_ text: String) -> RPTCPRemote? {
        var callsign: String?
        var address = Substring(text)
        if let at = address.lastIndex(of: "@") {
            let named = String(address[address.startIndex..<at])
            address = address[address.index(after: at)...]
            guard !named.isEmpty, !named.contains(" ") else { return nil }
            // `*@host:port` is the same as `host:port` (RP-4 §9.5).
            callsign = named == RPTCPOpening.anyStation ? nil : named
        }
        let host: Substring
        let portText: Substring
        if address.hasPrefix("[") {
            guard let close = address.firstIndex(of: "]"), address[address.index(after: close)...].hasPrefix(":") else { return nil }
            host = address[address.index(after: address.startIndex)..<close]
            portText = address[address.index(close, offsetBy: 2)...]
        } else {
            guard let colon = address.lastIndex(of: ":") else { return nil }
            host = address[address.startIndex..<colon]
            portText = address[address.index(after: colon)...]
        }
        guard !host.isEmpty, !host.contains(where: \.isWhitespace), let port = UInt16(portText), port > 0 else { return nil }
        return RPTCPRemote(callsign: callsign, host: String(host), port: port)
    }
}
