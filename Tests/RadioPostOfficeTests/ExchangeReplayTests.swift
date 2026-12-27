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

    @Test("api-office: enrolling with a device grant (§6.10)")
    func deviceGrants() async throws {
        let root = try VectorLoader.json(named: "api-office") as! [String: Any]
        var story = Replayer(world: try OfficeWorld())
        try await story.play(try Exchange.list(entries(root, "grants")))
        #expect(story.replayed[.enrollWithGrant] == 4)
        var cases = Replayer(world: try OfficeWorld())
        for exchanges in try caseExchanges(root, "grant_cases") { try await cases.play(exchanges) }
        // Of twenty, ten are not sent: one for another base URL, two with an address or operator
        // that is not the credential's, one signed by another key, five that are not grants, and
        // one beside a code.
        #expect(cases.replayed == [.enrollWithGrant: 10])
        #expect(cases.skipped == Array(repeating: "grant the client does not send", count: 10))
    }

    @Test("applications-radio: what became of an application made by radio, asked over the Internet (§6.11)")
    func applicationsByRadio() async throws {
        let root = try VectorLoader.json(named: "applications-radio") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "story")))
        // The rest are the gateway's and the operators' requests, and logins.
        #expect(replayer.replayed[.applicationStatus] == 1)
    }

    @Test("api-account: templates fetched and handed in (§4.7, §6.8)")
    func forms() async throws {
        let root = try VectorLoader.json(named: "api-account") as! [String: Any]
        var replayer = Replayer(world: try OfficeWorld())
        try await replayer.play(try Exchange.list(entries(root, "forms")))
        #expect(replayer.replayed[.formTemplate] == 2)
        #expect(replayer.replayed[.publishForm] == 1)
        var cases = Replayer(world: try OfficeWorld())
        for exchanges in try caseExchanges(root, "forms_cases") { try await cases.play(exchanges) }
        // One template not held; a gateway's token, the same template twice, and a published one.
        #expect(cases.replayed[.formTemplate] == 1)
        #expect(cases.replayed[.publishForm] == 4)
    }

    @Test("lists: kept by their owner, and who has a message (§6.9)")
    func mailingLists() async throws {
        let root = try VectorLoader.json(named: "lists") as! [String: Any]
        var story = Replayer(world: try OfficeWorld())
        try await story.play(try Exchange.list(entries(root, "story")))
        #expect(story.replayed == [.login: 5, .lists: 2, .replaceList: 2, .listMessages: 2])
        var cases = Replayer(world: try OfficeWorld())
        for exchanges in try caseExchanges(root, "cases") { try await cases.play(exchanges) }
        // Each case first keeps the list as the story does; seven then change it. Left out: a change
        // with a member missing, a list asked for with no token, and an address written with %40.
        let setUps = (root["cases"] as! [Any]).count
        #expect(cases.replayed[.replaceList] == setUps + 6)
        #expect(cases.replayed[.lists] == 1)
        #expect(cases.replayed[.listMessages] == 2)
    }

    @Test("roles: a trustee keeps a role mailbox's volunteers (§6.13)")
    func roleMailboxes() async throws {
        let root = try VectorLoader.json(named: "roles") as! [String: Any]
        var story = Replayer(world: try OfficeWorld())
        try await story.play(try Exchange.list(entries(root, "story")))
        #expect(story.replayed == [.login: 5, .enroll: 2, .roles: 5, .makeRoleCode: 1, .revokeRole: 1])
        var cases = Replayer(world: try OfficeWorld())
        for exchanges in try caseExchanges(root, "cases") { try await cases.play(exchanges) }
        // Of seven codes asked for, one names no callsign, which the client does not send.
        #expect(cases.replayed[.makeRoleCode] == 6)
        #expect(cases.replayed[.revokeRole] == 3)
        #expect(cases.replayed[.roles] == 2)
        #expect(cases.skipped.filter { $0 == "role request the client does not send" }.count == 1)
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
