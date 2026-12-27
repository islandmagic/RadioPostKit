// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

func decodeBase64URL(_ value: JSONValue?) -> Data {
    JWS.base64URLDecode(value?.string ?? "") ?? Data()
}

/// A `POST /direct` session as the vector writes it, as the report a client builds from its proofs.
func directReport(_ session: JSONValue) -> DirectSessionReport {
    func proof(_ value: JSONValue?) -> SessionProof {
        SessionProof(
            statement: decodeBase64URL(value?["statement"]),
            signature: decodeBase64URL(value?["signature"]),
            credential: decodeBase64URL(value?["credential"])
        )
    }
    func messages(_ value: JSONValue?) -> [ReportedMessage] {
        (value?.array ?? []).map {
            ReportedMessage(id: ContentID(text: $0["id"]?.string ?? "")!, air: decodeBase64URL($0["air"]))
        }
    }
    let nonce = session["nonce"]?.string.flatMap(JWS.base64URLDecode)
    return DirectSessionReport(
        role: DirectRole(rawValue: session["role"]?.string ?? "")!,
        proofs: SessionProofs(
            started: session["started"]!.uint!,
            mine: proof(session["mine"]),
            theirs: proof(session["theirs"])
        ),
        sent: messages(session["sent"]),
        received: messages(session["received"]),
        nonce: nonce
    )
}

/// An outcome as the vector writes it, without `text`.
func json(of outcome: DirectSessionOutcome) -> JSONValue {
    switch outcome {
    case .refused(let code, let name):
        return ["code": .int(Int64(code.rawValue)), "name": .string(name ?? code.name)]
    case .results(let results):
        return ["results": .array(results.map { result in
            var members: [String: JSONValue] = ["id": .string(result.id.text)]
            switch result.status {
            case .accepted: members["status"] = "accepted"
            case .duplicate: members["status"] = "duplicate"
            case .refused(let code, let name):
                members["status"] = "refused"
                members["code"] = .int(Int64(code.rawValue))
                members["name"] = .string(name ?? code.name)
            }
            if let sentOn = result.sentOn { members["sent_on"] = .array(sentOn.map(JSONValue.string)) }
            if let serial = result.serial { members["serial"] = .int(Int64(serial)) }
            return .object(members)
        })]
    }
}

/// What the client read of a list, as the vector writes it.
func json(of list: MailingList) -> JSONValue {
    var members: [String: JSONValue] = ["address": .string(list.address), "name": .string(list.name)]
    members["roles"] = .array(MailingList.Role.allCases.filter(list.roles.contains).map { .string($0.rawValue) })
    if let contents = list.contents {
        members["owners"] = .array(contents.owners.map(JSONValue.string))
        members["senders"] = .array(contents.senders.map(JSONValue.string))
        members["members"] = .array(contents.members.map(JSONValue.string))
        members["gateways"] = .array(contents.gateways.map(JSONValue.string))
    }
    return .object(members)
}

func json(of message: ListMessage) -> JSONValue {
    let members = message.members.map { member -> JSONValue in
        var entry: [String: JSONValue] = ["address": .string(member.address)]
        switch member.delivery {
        case .picked(let at):
            entry["state"] = "picked"
            if let at { entry["at"] = .int(Int64(at)) }
        case .waiting: entry["state"] = "waiting"
        case .sentOn: entry["state"] = "sent-on"
        case nil: break
        }
        return .object(entry)
    }
    return [
        "id": .string(message.id.text), "from": .string(message.from), "subject": .string(message.subject),
        "taken": .int(Int64(message.taken)), "members": .array(members),
    ]
}

func json(of role: RoleMailbox) -> JSONValue {
    var members: [String: JSONValue] = [
        "address": .string(role.address),
        "trustees": .array(role.trustees.map(JSONValue.string)),
        "credentials": .array(role.credentials.map { credential in
            [
                "serial": .int(Int64(credential.serial)), "operator": .string(credential.operatorCallsign),
                "device": .string(JWS.base64URLEncode(credential.device)),
                "flags": .int(Int64(credential.flags.rawValue)), "expires": .int(Int64(credential.expires)),
                "revoked": .bool(credential.isRevoked),
            ]
        }),
        "codes": .array(role.codes.map {
            ["operator": .string($0.operatorCallsign), "expires": .int(Int64($0.expires))]
        }),
    ]
    if let name = role.name { members["name"] = .string(name) }
    return .object(members)
}

func json(of code: EnrollmentCode) -> JSONValue {
    [
        "code": .string(code.code), "address": .string(code.address), "operator": .string(code.operatorCallsign),
        "flags": .int(Int64(code.flags.rawValue)), "expires": .int(Int64(code.expires)),
    ]
}

/// Plays a vector's exchanges through the client: each request the client sends must be the one the
/// vector shows, and what the client makes of the answer must be what the answer says. Exchanges of
/// gateways, operators and other endpoints this client does not have are left out, and listed.
struct Replayer {
    let world: OfficeWorld
    let baseURL: String
    /// How many times each call was replayed.
    private(set) var replayed: [Call: Int] = [:]
    private(set) var skipped: [String] = []

    /// The client's calls a vector may show.
    enum Call: Hashable {
        case login, enroll, enrollWithGrant, apply, applicationStatus, renew, updateSettings, acceptList
        case changeAcceptList, direct, formTemplate, publishForm
        case lists, replaceList, listMessages, roles, makeRoleCode, revokeRole
    }

    init(world: OfficeWorld, baseURL: String = radiopostAPI) {
        self.world = world
        self.baseURL = baseURL
    }

    mutating func play(_ exchanges: [Exchange]) async throws {
        var index = 0
        while index < exchanges.count {
            let exchange = exchanges[index]
            let next = index + 1 < exchanges.count ? exchanges[index + 1] : nil
            index += 1
            switch (exchange.method, exchange.path) {
            case ("POST", "/auth/challenge"):
                guard let next, next.path == "/auth/token" else { skipped.append(exchange.path); continue }
                index += 1
                try await login(challenge: exchange, token: next)
            case ("POST", "/enroll"): try await enroll(exchange)
            case ("POST", "/applications"): try await apply(exchange)
            case ("GET", _) where exchange.path.hasPrefix("/applications/"): try await applicationStatus(exchange)
            case ("POST", "/credentials"): try await renew(exchange)
            case ("PUT", "/settings"): try await updateSettings(exchange)
            case ("GET", "/accept-list"): try await acceptList(exchange)
            case ("POST", "/accept-list"): try await changeAcceptList(exchange)
            case ("POST", "/direct"): try await direct(exchange)
            case ("GET", _) where exchange.path.hasPrefix(Self.formsPrefix): try await formTemplate(exchange)
            case ("PUT", _) where exchange.path.hasPrefix(Self.formsPrefix): try await publishForm(exchange)
            case (_, _) where exchange.path.hasPrefix("/lists"): try await lists(exchange)
            case (_, _) where exchange.path.hasPrefix("/roles"): try await roles(exchange)
            default: skipped.append("\(exchange.method) \(exchange.path)")
            }
        }
    }

    // MARK: - One call each

    private mutating func login(challenge: Exchange, token: Exchange) async throws {
        let body = try #require(token.body)
        let credential = try #require(Credential(bytes: decodeBase64URL(body["credential"])))
        let signer = world.replaySigner(
            forPublicKey: credential.body.devicePublicKey,
            signature: decodeBase64URL(body["signature"])
        )
        let transport = ReplayTransport([challenge, token])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        await expectAnswer(token, transport) {
            try await client.login(credential: credential, signer: signer)
        } check: { session in
            let answer = token.answer
            #expect(session.login.token == answer?["token"]?.string)
            #expect(session.login.expires == answer?["expires"]?.uint)
            #expect(session.login.address == answer?["address"]?.string)
            #expect(session.login.operatorCallsign == answer?["operator"]?.string)
            #expect(session.login.flags.rawValue == answer?["flags"]?.uint)
            #expect(session.login.office == (answer?["office"]?.bool ?? false))
            #expect(session.login.renewOnly == (answer?["renew_only"]?.bool ?? false))
        }
        replayed[.login, default: 0] += 1
    }

    private mutating func enroll(_ exchange: Exchange) async throws {
        let body = try #require(exchange.body)
        guard body["grant"] == nil else {
            try await enrollWithGrant(exchange)
            return
        }
        let device = decodeBase64URL(body["device"])
        let code = body["code"]?.string ?? ""
        let signature = decodeBase64URL(body["signature"])
        // A signature made over another base URL is the vector's way to ask for `signature-invalid`:
        // a client cannot make it, so there is nothing to send.
        guard Ed25519.verify(
            context: .apiEnroll,
            data: APISignatures.enrollData(code: code, baseURL: baseURL),
            signature: signature,
            publicKey: device
        ) else {
            #expect(exchange.answer?["name"]?.string == "signature-invalid")
            skipped.append("enroll signed for another base URL")
            return
        }
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        await expectAnswer(exchange, transport) {
            try await client.enroll(
                address: body["address"]?.string ?? "",
                operatorCallsign: body["operator"]?.string ?? "",
                code: code,
                signer: world.replaySigner(forPublicKey: device, signature: signature)
            )
        } check: { credential in
            #expect(credential.bytes == decodeBase64URL(exchange.answer?["credential"]))
        }
        replayed[.enroll, default: 0] += 1
    }

    /// The client names neither address nor operator beside a grant (RP-5 §6.1: they may be left out).
    /// It cannot read a grant that is not one, sends none for another base URL, and signs with the
    /// new device's own key.
    private mutating func enrollWithGrant(_ shown: Exchange) async throws {
        var exchange = shown
        let body = try #require(shown.body)
        let text = body["grant"]?.string ?? ""
        let device = decodeBase64URL(body["device"])
        let signature = decodeBase64URL(body["signature"])
        guard let grant = DeviceGrant(text: text), grant.baseURL == baseURL, body["code"] == nil,
              shown.status < 300 || (body["address"] == nil && body["operator"] == nil),
              Ed25519.verify(
                  context: .apiEnroll,
                  data: APISignatures.enrollData(code: text, baseURL: baseURL),
                  signature: signature,
                  publicKey: device
              )
        else {
            #expect(shown.status >= 400)
            skipped.append("grant the client does not send")
            return
        }
        exchange.body = .object(try #require(body.object).filter { !["address", "operator"].contains($0.key) })
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        await expectAnswer(exchange, transport) {
            try await client.enroll(
                grant: grant, signer: world.replaySigner(forPublicKey: device, signature: signature)
            )
        } check: { credential in
            #expect(credential.bytes == decodeBase64URL(exchange.answer?["credential"]))
            #expect(credential.body.flags == grant.credential.body.flags)
        }
        replayed[.enrollWithGrant, default: 0] += 1
    }

    private static let formsPrefix = "/forms/"

    private mutating func formTemplate(_ exchange: Exchange) async throws {
        let written = String(exchange.path.dropFirst(Self.formsPrefix.count))
        guard let fingerprint = Data(hexString: written), fingerprint.count == FormTemplate.fingerprintByteCount,
              written == written.lowercased()
        else {
            skipped.append("form the client does not ask for")
            return
        }
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        await expectAnswer(exchange, transport) {
            try await client.formTemplate(fingerprint: fingerprint)
        } check: { template in
            #expect(template.canonicalEncoding == decodeBase64URL(exchange.answer?["template"]))
        }
        replayed[.formTemplate, default: 0] += 1
    }

    /// The client sends only a template it could read, at its own fingerprint, with its token.
    private mutating func publishForm(_ exchange: Exchange) async throws {
        guard exchange.token != nil,
              let template = try? FormTemplate(encoding: decodeBase64URL(exchange.body?["template"])),
              exchange.path == Self.formsPrefix + template.fingerprint.map({ String(format: "%02x", $0) }).joined()
        else {
            #expect(exchange.status >= 400)
            skipped.append("template the client does not send")
            return
        }
        let (session, transport) = self.session(exchange)
        await expectAnswer(exchange, transport) {
            try await session.publish(template)
        } check: { _ in }
        replayed[.publishForm, default: 0] += 1
    }

    /// The list or role mailbox a path names, when it is written as the client writes it.
    private func named(in path: String) -> (address: String, action: String?)? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[1].contains("@") else { return nil }
        return (parts[1], parts.count > 2 ? parts[2] : nil)
    }

    private mutating func lists(_ shown: Exchange) async throws {
        let exchange = shown.addressesLowercased(["owners", "senders", "members"])
        let (session, transport) = self.session(exchange)
        guard exchange.token != nil else {
            skipped.append("lists with no token")
            return
        }
        if exchange.path == "/lists" {
            await expectAnswer(exchange, transport) {
                try await session.lists()
            } check: { lists in
                #expect(JSONValue.array(lists.map(json(of:))) == exchange.answer?["lists"])
            }
            replayed[.lists, default: 0] += 1
        } else if let (address, action) = named(in: exchange.path), action == "messages" {
            await expectAnswer(exchange, transport) {
                try await session.listMessages(address)
            } check: { messages in
                #expect(JSONValue.array(messages.map(json(of:))) == exchange.answer?["messages"])
            }
            replayed[.listMessages, default: 0] += 1
        } else if let (address, _) = named(in: exchange.path), let body = exchange.body,
                  let name = body["name"]?.string, let owners = body["owners"]?.strings,
                  let senders = body["senders"]?.strings, let members = body["members"]?.strings,
                  let gateways = body["gateways"]?.strings {
            let contents = MailingList.Contents(
                name: name, owners: owners, senders: senders, members: members, gateways: gateways
            )
            await expectAnswer(exchange, transport) {
                try await session.replaceList(address, with: contents)
            } check: { list in
                #expect(json(of: list) == exchange.answer)
            }
            replayed[.replaceList, default: 0] += 1
        } else {
            skipped.append("list request the client does not send")
        }
    }

    private mutating func roles(_ exchange: Exchange) async throws {
        let (session, transport) = self.session(exchange)
        if exchange.path == "/roles" {
            await expectAnswer(exchange, transport) {
                try await session.roles()
            } check: { roles in
                #expect(JSONValue.array(roles.map(json(of:))) == exchange.answer?["roles"])
            }
            replayed[.roles, default: 0] += 1
            return
        }
        guard let (address, action) = named(in: exchange.path),
              let callsign = exchange.body?["operator"]?.string
        else {
            skipped.append("role request the client does not send")
            return
        }
        if action == "codes" {
            await expectAnswer(exchange, transport) {
                try await session.makeRoleCode(address, operatorCallsign: callsign)
            } check: { code in
                #expect(json(of: code) == exchange.answer)
                #expect(!"\(code) \(String(reflecting: code))".contains(code.code))
            }
            replayed[.makeRoleCode, default: 0] += 1
        } else {
            await expectAnswer(exchange, transport) {
                try await session.revokeRole(address, operatorCallsign: callsign)
            } check: { serials in
                #expect(JSONValue.array(serials.map { .int(Int64($0)) }) == exchange.answer?["revoked"])
            }
            replayed[.revokeRole, default: 0] += 1
        }
    }

    private mutating func apply(_ exchange: Exchange) async throws {
        let body = try #require(exchange.body)
        let device = decodeBase64URL(body["device"])
        let signature = decodeBase64URL(body["signature"])
        let address = body["address"]?.string ?? ""
        let operatorCallsign = body["operator"]?.string ?? ""
        guard Ed25519.verify(
            context: .apiApply,
            data: APISignatures.applyData(address: address, operatorCallsign: operatorCallsign, baseURL: baseURL),
            signature: signature,
            publicKey: device
        ), body["contact"]?.string != nil, address == Address.lowercased(address) else {
            skipped.append("application the client cannot make")
            return
        }
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        await expectAnswer(exchange, transport) {
            try await client.apply(
                address: address,
                operatorCallsign: operatorCallsign,
                name: body["name"]?.string ?? "",
                contact: body["contact"]?.string ?? "",
                signer: world.replaySigner(forPublicKey: device, signature: signature)
            )
        } check: { ticket in
            #expect(ticket.id == exchange.answer?["application"]?.string)
            expect(ticket.status, saidBy: exchange.answer)
        }
        replayed[.apply, default: 0] += 1
    }

    private mutating func applicationStatus(_ exchange: Exchange) async throws {
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        let id = String(exchange.path.dropFirst("/applications/".count))
        await expectAnswer(exchange, transport) {
            try await client.applicationStatus(id: id)
        } check: { status in
            expect(status, saidBy: exchange.answer)
        }
        replayed[.applicationStatus, default: 0] += 1
    }

    private func expect(_ status: ApplicationStatus, saidBy answer: JSONValue?) {
        switch status {
        case .pending(let expires):
            #expect(answer?["status"]?.string == "pending")
            #expect(expires == answer?["expires"]?.uint)
        case .approved(let credential):
            #expect(answer?["status"]?.string == "approved")
            #expect(credential.bytes == decodeBase64URL(answer?["credential"]))
        case .declined(let text):
            #expect(answer?["status"]?.string == "declined")
            #expect(text == answer?["text"]?.string)
        case .postcard:
            #expect(answer?["status"]?.string == "postcard")
        }
    }

    private mutating func renew(_ exchange: Exchange) async throws {
        let (session, transport) = self.session(exchange)
        await expectAnswer(exchange, transport) {
            try await session.renewCredential()
        } check: { credential in
            #expect(credential.bytes == decodeBase64URL(exchange.answer?["credential"]))
        }
        replayed[.renew, default: 0] += 1
    }

    private mutating func updateSettings(_ exchange: Exchange) async throws {
        let body = try #require(exchange.body)
        let (session, transport) = self.session(exchange)
        let settings = AccountSettings(
            usualGateways: body["usual_gateways"]?.strings,
            autoBytes: body["auto_bytes"]?.uint,
            attachBytes: body["attach_bytes"]?.uint,
            radioSkipsRead: body["radio_skips_read"]?.bool,
            acceptOnSend: body["accept_on_send"]?.bool
        )
        await expectAnswer(exchange, transport) {
            try await session.updateSettings(settings)
        } check: { _ in }
        replayed[.updateSettings, default: 0] += 1
    }

    private mutating func acceptList(_ exchange: Exchange) async throws {
        let (session, transport) = self.session(exchange)
        await expectAnswer(exchange, transport) {
            try await session.acceptList()
        } check: { entries in
            #expect(entries == exchange.answer?["entries"]?.strings)
        }
        replayed[.acceptList, default: 0] += 1
    }

    private mutating func changeAcceptList(_ shown: Exchange) async throws {
        let exchange = shown.addressesLowercased(["add", "remove"])
        let body = try #require(exchange.body)
        let (session, transport) = self.session(exchange)
        await expectAnswer(exchange, transport) {
            try await session.changeAcceptList(
                add: body["add"]?.strings ?? [],
                remove: body["remove"]?.strings ?? []
            )
        } check: { entries in
            #expect(entries == exchange.answer?["entries"]?.strings)
        }
        replayed[.changeAcceptList, default: 0] += 1
    }

    private mutating func direct(_ exchange: Exchange) async throws {
        let body = try #require(exchange.body)
        let reports = (body["sessions"]?.array ?? []).map(directReport)
        let (session, transport) = self.session(exchange)
        await expectAnswer(exchange, transport) {
            try await session.reportDirect(reports)
        } check: { outcomes in
            let expected = exchange.answer?["sessions"]?.array?.map(\.forPeopleRemoved)
            #expect(outcomes.map(json(of:)) == expected)
        }
        replayed[.direct, default: 0] += 1
    }

    // MARK: - Plumbing

    private func session(_ exchange: Exchange) -> (OfficeSession, ReplayTransport) {
        let transport = ReplayTransport([exchange])
        let client = OfficeClient(baseURL: baseURL, transport: transport)
        let login = LoginToken(
            token: exchange.token ?? "", expires: 0, address: "", operatorCallsign: "", flags: []
        )
        return (OfficeSession(client: client, login: login), transport)
    }

    /// The call's value must be what a success says; its failure what a problem says.
    private func expectAnswer<Value: Sendable>(
        _ exchange: Exchange,
        _ transport: ReplayTransport,
        call: () async throws -> Value,
        check: (Value) -> Void
    ) async {
        let location = "\(exchange.method) \(exchange.path)"
        do {
            let value = try await call()
            #expect(exchange.status < 300, "\(location) succeeded, the vector says \(exchange.status)")
            check(value)
        } catch OfficeError.problem(let problem) {
            #expect(problem.status == exchange.status, "\(location)")
            #expect(problem.error?.rawValue == exchange.answer?["code"]?.uint, "\(location)")
            #expect(problem.name == exchange.answer?["name"]?.string, "\(location)")
            #expect(problem.operates == exchange.answer?["operates"]?.string, "\(location)")
        } catch {
            Issue.record("\(location): \(error)")
        }
        let mismatches = await transport.mismatches
        #expect(mismatches.isEmpty, Comment(rawValue: "\(location): \(mismatches.joined(separator: "; "))"))
        #expect(await transport.isDrained, "\(location): the client sent less than the vector shows")
    }
}
