// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostModem

/// RP-4 §9.5: the opening lines of the TCP adapter, and the remotes a call goes to.
@Suite("RP-4 TCP opening")
struct TCPOpeningTests {
    @Test("the lines are written as §9.5 says")
    func writing() {
        #expect(RPTCPOpening.line(for: .init(caller: "KK4ODA", called: "N1CALL-10")) == Data("RPTCP 1 KK4ODA N1CALL-10\n".utf8))
        #expect(RPTCPOpening.line(for: .init(caller: "KK4ODA", called: "*")) == Data("RPTCP 1 KK4ODA *\n".utf8))
        #expect(RPTCPOpening.line(for: .accepted(callsign: "N1CALL-10")) == Data("OK N1CALL-10\n".utf8))
        #expect(RPTCPOpening.line(for: .declined(code: .busy)) == Data("NO busy\n".utf8))
        #expect(RPTCPOpening.line(for: .declined(code: .refused)) == Data("NO refused\n".utf8))
    }

    @Test("the lines read back, and only those")
    func reading() {
        #expect(RPTCPOpening.readCall("RPTCP 1 KK4ODA N1CALL-10") == .init(caller: "KK4ODA", called: "N1CALL-10"))
        #expect(RPTCPOpening.readAnswer("OK N1CALL-10") == .accepted(callsign: "N1CALL-10"))
        #expect(RPTCPOpening.readAnswer("NO busy") == .declined(code: .busy))
        let notCalls = ["", "RPTCP", "RPTCP 1 KK4ODA", "RPTCP 2 KK4ODA N1CALL", "rptcp 1 KK4ODA N1CALL", "RPTCP 1 KK4ODA  N1CALL",
                        "RPTCP 1 KK4ODA N1CALL extra", "HELLO 1 A B"]
        for line in notCalls {
            #expect(RPTCPOpening.readCall(line) == nil, "\(line)")
        }
        let notAnswers = ["", "OK", "OK A B", "MAYBE busy", "ok A", "NO"]
        for line in notAnswers {
            #expect(RPTCPOpening.readAnswer(line) == nil, "\(line)")
        }
    }

    @Test("the reader splits the line from the bytes after it, in any pieces")
    func reader() {
        var reader = RPTCPOpeningReader()
        #expect(reader.push(Data("OK N1".utf8)) == nil)
        #expect(reader.push(Data("CALL\nrest".utf8)) == .line("OK N1CALL", rest: Data("rest".utf8)))
        var whole = RPTCPOpeningReader()
        #expect(whole.push(Data("NO busy\n".utf8)) == .line("NO busy", rest: Data()))
    }

    @Test("a line of 200 bytes is read; a longer one, or one that is not ASCII, ends the connection")
    func limits() {
        let longest = String(repeating: "A", count: RPTCPOpening.maximumLineBytes)
        var fits = RPTCPOpeningReader()
        #expect(fits.push(Data((longest + "\n").utf8)) == .line(longest, rest: Data()))
        var tooLong = RPTCPOpeningReader()
        #expect(tooLong.push(Data((longest + "A\n").utf8)) == .refused)
        var endless = RPTCPOpeningReader()
        #expect(endless.push(Data(repeating: UInt8(ascii: "A"), count: RPTCPOpening.maximumLineBytes + 1)) == .refused)
        var notASCII = RPTCPOpeningReader()
        #expect(notASCII.push(Data([0x4F, 0x4B, 0x20, 0xC3, 0xA9, 0x0A])) == .refused)
    }

    @Test("a remote is CALLSIGN@host:port, host:port, *@host:port, or a name the operator maps (RP-4 §9.5)")
    func remotes() {
        #expect(RPTCPRemote("N1CALL-10@gw.example.net:8774") == RPTCPRemote(callsign: "N1CALL-10", host: "gw.example.net", port: 8774))
        #expect(RPTCPRemote("10.0.0.7:9000") == RPTCPRemote(callsign: nil, host: "10.0.0.7", port: 9000))
        #expect(RPTCPRemote("*@10.0.0.7:9000") == RPTCPRemote(callsign: nil, host: "10.0.0.7", port: 9000))
        #expect(RPTCPRemote("N1CALL@[fe80::1]:8774") == RPTCPRemote(callsign: "N1CALL", host: "fe80::1", port: 8774))
        #expect(RPTCPRemote("10.0.0.7:9000")?.called == "*")
        #expect(RPTCPRemote("*@10.0.0.7:9000")?.called == "*")
        #expect(RPTCPRemote("N1CALL@h:1")?.called == "N1CALL")
        let names = [
            "gateway": "N1CALL-10@gw.example.net:8774",
            "RPTEST-1": "10.0.0.7:8774",
            "RPTEST-2": "10.0.0.7:8774",
        ]
        #expect(RPTCPRemote("gateway", names: names) == RPTCPRemote(callsign: "N1CALL-10", host: "gw.example.net", port: 8774))
        #expect(RPTCPRemote("RPTEST-1", names: names) == RPTCPRemote(callsign: "RPTEST-1", host: "10.0.0.7", port: 8774))
        #expect(RPTCPRemote("RPTEST-2", names: names) == RPTCPRemote(callsign: "RPTEST-2", host: "10.0.0.7", port: 8774))
        for text in ["", "gateway", "N1CALL", "host:", "host:0", "host:70000", "@host:1", "a b@host:1", "[::1]", "N1CALL@:8774"] {
            #expect(RPTCPRemote(text) == nil, "\(text)")
        }
    }
}
