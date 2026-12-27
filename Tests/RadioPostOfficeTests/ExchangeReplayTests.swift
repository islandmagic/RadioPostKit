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
        // Four enrollments (a fifth is signed for another base URL), six logins, four settings, five gateway registrations.
        #expect(replayer.replayed == 19, "replayed \(replayer.replayed)")
    }

    @Test("api-account: renewal, the accept list, settings")
    func apiAccount() async throws {
        let root = try VectorLoader.json(named: "api-account") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "renewal")))
        for exchanges in try caseExchanges(root, "renewal_cases") { try await replayer.play(exchanges) }
        try await replayer.play(try Exchange.list(entries(root, "accept_list")))
        // Eleven logins, two renewals, seven accept-list calls, a settings update.
        #expect(replayer.replayed == 21, "replayed \(replayer.replayed)")
    }

    @Test("api-office: the applicant's side, logins and enrollment")
    func apiOffice() async throws {
        let root = try VectorLoader.json(named: "api-office") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "story")))
        for exchanges in try caseExchanges(root, "cases") { try await replayer.play(exchanges) }
        // Fourteen logins, two enrollments, nineteen applications less the two a client cannot
        // make (signed for another base URL; without `contact`), one gateway registration, and seven status calls.
        #expect(replayer.replayed == 43, "replayed \(replayer.replayed)")
        // What is left out is the operator's endpoints, which this kit does not have.
        let leftOut = replayer.skipped.filter { !$0.contains("/office/") }
        #expect(leftOut == ["application the client cannot make", "application the client cannot make", "POST /gateways"])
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
        #expect(radiopost.replayed == 5, "replayed \(radiopost.replayed)")
        #expect(hampost.replayed == 2, "replayed \(hampost.replayed)")
    }
}
