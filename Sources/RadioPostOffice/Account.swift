// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// `GET /settings` and `PUT /settings` (RP-5 §6.3). `PUT` replaces the settings whole: a member
/// left `nil` is not sent and takes its default at the post office. To change one member, read the
/// settings, change it, and send them all. A member is `nil` when the post office did not give it.
public struct AccountSettings: Sendable, Hashable {
    /// Callsigns of the gateways copies are placed ahead at (RP-5 §5.8).
    public var usualGateways: [String]?
    /// A default for the client's `auto` (RP-3 §5.1).
    public var autoBytes: UInt64?
    /// Mail from the Internet carries its attachments up to this air-form size (RP-6 §2.4).
    public var attachBytes: UInt64?
    /// Mail already read in a mail program is not offered by radio.
    public var radioSkipsRead: Bool?
    /// Mail the user sends adds its recipients to the accept list (RP-5 §6.5).
    public var acceptOnSend: Bool?

    public init(
        usualGateways: [String]? = nil,
        autoBytes: UInt64? = nil,
        attachBytes: UInt64? = nil,
        radioSkipsRead: Bool? = nil,
        acceptOnSend: Bool? = nil
    ) {
        self.usualGateways = usualGateways
        self.autoBytes = autoBytes
        self.attachBytes = attachBytes
        self.radioSkipsRead = radioSkipsRead
        self.acceptOnSend = acceptOnSend
    }

    init(_ value: JSONValue) {
        self.init(
            usualGateways: value["usual_gateways"]?.strings,
            autoBytes: value["auto_bytes"]?.uint,
            attachBytes: value["attach_bytes"]?.uint,
            radioSkipsRead: value["radio_skips_read"]?.bool,
            acceptOnSend: value["accept_on_send"]?.bool
        )
    }

    var json: JSONValue {
        var members: [String: JSONValue] = [:]
        if let usualGateways { members["usual_gateways"] = .array(usualGateways.map(JSONValue.string)) }
        if let autoBytes { members["auto_bytes"] = .int(Int64(autoBytes)) }
        if let attachBytes { members["attach_bytes"] = .int(Int64(attachBytes)) }
        if let radioSkipsRead { members["radio_skips_read"] = .bool(radioSkipsRead) }
        if let acceptOnSend { members["accept_on_send"] = .bool(acceptOnSend) }
        return .object(members)
    }
}

/// `POST /applications`' answer (RP-5 §6.7).
public struct ApplicationTicket: Sendable, Hashable {
    /// `ap_` and 16 random bytes in base64url, which only the applicant is given.
    public var id: String
    /// Where the application stands already: `pending`, or `approved` with its credential at a
    /// post office with automatic approval.
    public var status: ApplicationStatus

    public init(id: String, status: ApplicationStatus) {
        self.id = id
        self.status = status
    }
}

/// Where an application stands (RP-5 §6.7).
public enum ApplicationStatus: Sendable, Hashable {
    case pending(expires: UInt64)
    /// The credential, issued for the application's device key. The client takes it as from an
    /// enrollment.
    case approved(Credential)
    case declined(text: String?)
    /// The operator sends an enrollment code by post: the applicant enrolls with it (RP-5 §6.1).
    case postcard
}

extension OfficeClient {
    /// RP-5 §6.1: a new device enrolls with the one-time code its post office's operator gave the
    /// user. `signer` is the new device key; its signature over the code and this base URL proves
    /// the client holds it. A refused attempt leaves the code good until it expires.
    public func enroll(
        address: String,
        operatorCallsign: String,
        code: String,
        signer: Signer
    ) async throws -> Credential {
        let path = "/enroll"
        let signature = try APISignatures.enroll(code: code, baseURL: baseURL, signer: signer)
        let answer = try await sendForObject("POST", path, body: [
            "address": .string(Address.lowercased(address)),
            "operator": .string(operatorCallsign),
            "code": .string(code),
            "device": .string(JWS.base64URLEncode(signer.publicKey)),
            "signature": .string(JWS.base64URLEncode(signature)),
        ])
        return try Self.issuedCredential(in: answer, as: path, forDevice: signer.publicKey)
    }

    /// RP-5 §6.1, §6.10: a new device enrolls with a grant that one of the account's devices made.
    /// `signer` is the new device key. The post office takes grants only when its info document says
    /// so (`InfoDocument.takesDeviceGrants`). A refused attempt leaves the grant good until it expires.
    public func enroll(grant: DeviceGrant, signer: Signer) async throws -> Credential {
        guard grant.baseURL == baseURL else {
            throw OfficeError.invalidArgument("the grant is for another post office")
        }
        let path = "/enroll"
        let text = grant.text
        let signature = try APISignatures.enroll(code: text, baseURL: baseURL, signer: signer)
        let answer = try await sendForObject("POST", path, body: [
            "grant": .string(text),
            "device": .string(JWS.base64URLEncode(signer.publicKey)),
            "signature": .string(JWS.base64URLEncode(signature)),
        ])
        let credential = try Self.issuedCredential(in: answer, as: path, forDevice: signer.publicKey)
        let granting = grant.credential.body
        guard Address.same(credential.body.address, granting.address),
              credential.body.operatorCallsign == granting.operatorCallsign
        else {
            throw OfficeError.malformedResponse("\(path): credential is for another account")
        }
        return credential
    }

    /// RP-5 §6.7: asks for an account from a new device, without a code. The post office checks the
    /// form of every member; this client sends what it is given.
    public func apply(
        address: String,
        operatorCallsign: String,
        name: String,
        contact: String,
        signer: Signer
    ) async throws -> ApplicationTicket {
        let path = "/applications"
        let address = Address.lowercased(address)
        let signature = try APISignatures.apply(
            address: address, operatorCallsign: operatorCallsign, baseURL: baseURL, signer: signer
        )
        let answer = try await sendForObject("POST", path, body: [
            "address": .string(address),
            "operator": .string(operatorCallsign),
            "name": .string(name),
            "contact": .string(contact),
            "device": .string(JWS.base64URLEncode(signer.publicKey)),
            "signature": .string(JWS.base64URLEncode(signature)),
        ])
        return ApplicationTicket(
            id: try Self.required("application", in: answer, as: path),
            status: try Self.applicationStatus(in: answer, as: path, forDevice: signer.publicKey)
        )
    }

    /// RP-5 §6.7: where an application stands; no token. `device` is the key it was made with: an
    /// approved credential for another key is refused.
    public func applicationStatus(id: String, device: Data? = nil) async throws -> ApplicationStatus {
        let path = "/applications/\(id)"
        return try Self.applicationStatus(in: try await sendForObject("GET", path), as: path, forDevice: device)
    }

    private static func applicationStatus(
        in answer: JSONValue,
        as path: String,
        forDevice device: Data?
    ) throws -> ApplicationStatus {
        switch try Self.required("status", in: answer, as: path) {
        case "pending":
            return .pending(expires: try Self.number("expires", in: answer, as: path))
        case "approved":
            return .approved(try Self.issuedCredential(in: answer, as: path, forDevice: device))
        case "declined":
            return .declined(text: answer["text"]?.string)
        case "postcard":
            return .postcard
        default:
            throw OfficeError.malformedResponse("\(path): unknown status")
        }
    }

    /// A credential the post office issued: the device key must be the one that asked.
    static func issuedCredential(in answer: JSONValue, as path: String, forDevice device: Data?) throws -> Credential {
        let credential = try credential(in: answer, as: path)
        if let device, credential.body.devicePublicKey != device {
            throw OfficeError.malformedResponse("\(path): credential is for another device key")
        }
        return credential
    }
}

extension OfficeSession {
    /// RP-5 §6.2: a new credential with the same address, operator, device key and flags. The one
    /// the token came from stays valid until it expires. A credential expired for less than 30 days,
    /// or refused only because the post office revoked the key that signed it, still logs in for
    /// this alone (`LoginToken.renewOnly`). Any other expired or revoked one cannot log in: the
    /// device enrolls again (RP-5 §6.1).
    public func renewCredential() async throws -> Credential {
        let path = "/credentials"
        let answer = try await sendForObject("POST", path, body: .object([:]))
        return try OfficeClient.issuedCredential(in: answer, as: path, forDevice: nil)
    }

    /// RP-5 §6.3.
    public func settings() async throws -> AccountSettings {
        AccountSettings(try await sendForObject("GET", "/settings"))
    }

    /// RP-5 §6.3: replaces the settings whole with the members that are set; omit a member to take
    /// its default. Read, change, and send all held fields to change one.
    public func updateSettings(_ settings: AccountSettings) async throws {
        _ = try await send("PUT", "/settings", body: settings.json)
    }

    /// RP-5 §6.5: addresses, or whole domains written `@domain`, in the order they were added.
    public func acceptList() async throws -> [String] {
        try Self.entries(of: try await sendForObject("GET", "/accept-list"))
    }

    /// RP-5 §6.5: `add` is applied first, then `remove`. Entries are sent in lowercase (RP-0 §6.2).
    /// The post office refuses any that is neither an address nor `@domain` (`malformed`), changing
    /// nothing. Returns the list as it now stands.
    @discardableResult
    public func changeAcceptList(add: [String] = [], remove: [String] = []) async throws -> [String] {
        var members: [String: JSONValue] = [:]
        if !add.isEmpty { members["add"] = .array(add.map { .string(Address.lowercased($0)) }) }
        if !remove.isEmpty { members["remove"] = .array(remove.map { .string(Address.lowercased($0)) }) }
        return try Self.entries(of: try await sendForObject("POST", "/accept-list", body: .object(members)))
    }

    private static func entries(of answer: JSONValue) throws -> [String] {
        guard let entries = answer["entries"]?.strings else {
            throw OfficeError.malformedResponse("/accept-list: no entries")
        }
        return entries
    }
}
