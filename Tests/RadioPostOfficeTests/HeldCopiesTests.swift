// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import Testing

/// RP-5 §6.12, the user's part. There are no vectors: the answers are those of the text.
@Suite("RP-5 §6.12 copies held at another post office")
struct HeldCopiesTests {
    private func session(_ method: String, _ path: String, body: [String: Any]? = nil, status: Int = 200, answer: [String: Any]) throws -> (OfficeSession, ReplayTransport) {
        var request: [String: Any] = ["method": method, "path": path, "authorization": "Bearer tok"]
        request["body"] = body
        let exchange = try #require(try Exchange([
            "at": 0, "who": "Ana", "request": request, "response": ["status": status, "body": answer],
        ]))
        let transport = ReplayTransport([exchange])
        let login = LoginToken(token: "tok", expires: 0, address: "", operatorCallsign: "", flags: [])
        return (OfficeSession(client: OfficeClient(baseURL: radiopostAPI, transport: transport), login: login), transport)
    }

    private static var choice: [String: Any] {
        [
            "holder": "hampost.org", "holder_api": hampostAPI, "on": true, "state": "on",
            "keep_days": 7, "keep_mb": 50, "asked_at": 1_798_203_448,
        ]
    }

    private static var notFound: [String: Any] { ["status": 404, "code": 15, "name": "unknown-message"] }

    @Test("the choice, read and set at the user's own post office")
    func choice() async throws {
        let (reading, read) = try session("GET", "/held-copies", answer: Self.choice)
        let choice = try #require(try await reading.heldCopiesChoice())
        #expect(choice.holder == "hampost.org")
        #expect(choice.holderAPI == hampostAPI)
        #expect(choice.isOn)
        #expect(choice.state == .on)
        #expect(choice.keepDays == 7)
        #expect(choice.keepMegabytes == 50)
        #expect(choice.askedAt == 1_798_203_448)
        #expect(await read.mismatches.isEmpty)

        let (setting, set) = try session("PUT", "/held-copies", body: ["on": false], answer: [
            "holder": NSNull(), "holder_api": NSNull(), "on": false, "state": "a later one",
        ])
        let off = try await setting.chooseHeldCopies(false)
        #expect(!off.isOn)
        #expect(off.holder == nil)
        #expect(off.state == nil)
        #expect(await set.mismatches.isEmpty)
    }

    @Test("a post office without held copies, and a holder that keeps none, answer 404: nothing")
    func none() async throws {
        let (home, _) = try session("GET", "/held-copies", status: 404, answer: Self.notFound)
        #expect(try await home.heldCopiesChoice() == nil)
        let (holder, _) = try session("GET", "/held-copies/held", status: 404, answer: Self.notFound)
        #expect(try await holder.heldCopies() == nil)
    }

    @Test("the copies at the holder, oldest first, still sealed")
    func held() async throws {
        let sealed = Data("RADIOPOST-DEVICES-1\n".utf8)
        let (holder, transport) = try session("GET", "/held-copies/held", answer: [
            "home": "radiopost.org", "answered_at": 1_798_203_448,
            "messages": [["id": "20b9d4854a80a7e4eeb68ce2", "received": 1_798_203_000, "bytes": 2411, "sealed": JWS.base64URLEncode(sealed)]],
        ])
        let copies = try #require(try await holder.heldCopies())
        #expect(copies.home == "radiopost.org")
        #expect(copies.answeredAt == 1_798_203_448)
        let copy = try #require(copies.messages.first)
        #expect(copy.sealed == sealed)
        #expect(copy.received == 1_798_203_000)
        #expect(copy.bytes == 2411)
        let device = try Ed25519.PrivateKeySigner(seed: Data(repeating: 7, count: 32))
        #expect(throws: SealedToDevicesError.malformed) { try copy.open(with: device) }
        #expect(await transport.mismatches.isEmpty)
    }

    @Test("an address in a path stays one segment, in lowercase")
    func path() async throws {
        let (session, transport) = try session("GET", "/lists/a%2Fb%3Fc@radiopost.org/messages", answer: ["messages": []])
        #expect(try await session.listMessages("A/b?c@RadioPost.org").isEmpty)
        #expect(await transport.mismatches.isEmpty)
    }
}
