// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 client flows replayed from the vectors")
struct ExchangeReplayTests {
    private func entries(_ root: [String: Any], _ key: String) -> [[String: Any]] {
        root[key] as! [[String: Any]]
    }

    private func caseExchanges(_ root: [String: Any], _ key: String) throws -> [[Exchange]] {
        try entries(root, key).map { try Exchange.list($0["exchanges"] as? [[String: Any]] ?? []) }
    }

    @Test("api-exchanges: enrollment, logins, an expired token")
    func apiExchanges() async throws {
        let root = try VectorLoader.json(named: "api-exchanges") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "story")))
        for exchanges in try caseExchanges(root, "cases") { try await replayer.play(exchanges) }
        try await replayer.play(try Exchange.list(entries(root, "report")))
        // A fifth enrollment is signed for another base URL.
        #expect(replayer.replayed == [.login: 15, .enroll: 4, .updateSettings: 5])
    }

    @Test("api-account: renewal, the accept list, settings")
    func apiAccount() async throws {
        let root = try VectorLoader.json(named: "api-account") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "renewal")))
        for exchanges in try caseExchanges(root, "renewal_cases") { try await replayer.play(exchanges) }
        try await replayer.play(try Exchange.list(entries(root, "accept_list")))
        #expect(replayer.replayed == [
            .login: 11, .renew: 2, .acceptList: 4, .changeAcceptList: 3, .updateSettings: 1,
        ])
    }

    @Test("api-office: the applicant's side, logins and enrollment")
    func apiOffice() async throws {
        let root = try VectorLoader.json(named: "api-office") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "story")))
        for exchanges in try caseExchanges(root, "cases") { try await replayer.play(exchanges) }
        // Nineteen applications, less three a client cannot make: signed for another base URL,
        // without `contact`, and with an address in capitals.
        #expect(replayer.replayed == [.login: 17, .enroll: 2, .apply: 16, .applicationStatus: 7])
        // What is left out is the operator's endpoints, which this kit does not have.
        let leftOut = replayer.skipped.filter { !$0.contains("/office/") }
        #expect(leftOut == ["application the client cannot make", "application the client cannot make", "application the client cannot make", "POST /gateways"])
    }

    @Test("api-office: a post office with automatic approval gives the credential at once (§6.7)")
    func automaticApproval() async throws {
        let root = try VectorLoader.json(named: "api-office") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "automatic")))
        #expect(replayer.replayed == [.login: 1, .apply: 3, .applicationStatus: 1])
        #expect(replayer.skipped == [])
    }

    @Test("direct: both stations' reports and the refusals")
    func direct() async throws {
        let root = try VectorLoader.json(named: "direct") as! [String: Any]
        let world = try OfficeWorld()
        var radiopost = Replayer(world: world, baseURL: radiopostAPI)
        try await radiopost.play(try Exchange.list(entries(root, "radiopost")))
        var hampost = Replayer(world: world, baseURL: hampostAPI)
        try await hampost.play(try Exchange.list(entries(root, "hampost")))
        // Two logins and three reports at radiopost.org (the same again, and a gateway's token);
        // Ana's login and report at hampost.org.
        #expect(radiopost.replayed == [.login: 2, .direct: 3])
        #expect(hampost.replayed == [.login: 1, .direct: 1])
    }
}
