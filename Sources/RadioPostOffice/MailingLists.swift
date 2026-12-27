// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A list the user is named in (RP-5 §6.9): an address whose mail goes to its members.
public struct MailingList: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable, CaseIterable {
        case owner, sender, member
    }

    /// What an owner may change, and an owner or a sender sees.
    public struct Contents: Sendable, Hashable {
        /// What clients show for the list. May be empty.
        public var name: String
        /// Addresses that may change the list. At least one.
        public var owners: [String]
        /// Addresses that may write to it, and see who has its mail.
        public var senders: [String]
        public var members: [String]
        /// Callsigns of the gateways its mail is held at.
        public var gateways: [String]

        public init(name: String, owners: [String], senders: [String], members: [String], gateways: [String]) {
            self.name = name
            self.owners = owners
            self.senders = senders
            self.members = members
            self.gateways = gateways
        }

        init?(_ value: JSONValue) {
            guard let name = value["name"]?.string,
                  let owners = value["owners"]?.strings, let senders = value["senders"]?.strings,
                  let members = value["members"]?.strings, let gateways = value["gateways"]?.strings
            else {
                return nil
            }
            self.init(name: name, owners: owners, senders: senders, members: members, gateways: gateways)
        }

        var json: JSONValue {
            func addresses(_ list: [String]) -> JSONValue { .array(list.map { .string(Address.lowercased($0)) }) }
            return [
                "name": .string(name),
                "owners": addresses(owners),
                "senders": addresses(senders),
                "members": addresses(members),
                "gateways": .array(gateways.map(JSONValue.string)),
            ]
        }
    }

    public var address: String
    public var name: String
    /// The sets the user is in. A role this kit does not know is left out.
    public var roles: Set<Role>
    /// `nil` for a user who is a member alone: they see no more than the address, name and roles.
    public var contents: Contents?

    init(_ value: JSONValue, as path: String) throws {
        address = try OfficeClient.required("address", in: value, as: path)
        name = try OfficeClient.required("name", in: value, as: path)
        roles = Set((value["roles"]?.array ?? []).compactMap { $0.string.flatMap(Role.init(rawValue:)) })
        contents = Contents(value)
    }
}

/// A message sent to a list in the last 30 days, and how far it has got (RP-5 §6.9).
public struct ListMessage: Sendable, Hashable {
    public enum Delivery: Sendable, Hashable {
        /// Picked up; `at` is when the post office learned it.
        case picked(at: UInt64?)
        case waiting
        /// Sent on to a member with no account here: the post office knows nothing more of it.
        case sentOn
    }

    public struct Member: Sendable, Hashable {
        public var address: String
        /// `nil` for a state this kit does not know.
        public var delivery: Delivery?
    }

    public var id: ContentID
    public var from: String
    public var subject: String
    /// When the post office took it.
    public var taken: UInt64
    /// Those it went to, in the list's order then, without the sender.
    public var members: [Member]

    init(_ value: JSONValue, as path: String) throws {
        guard let id = ContentID(text: try OfficeClient.required("id", in: value, as: path)) else {
            throw OfficeError.malformedResponse("\(path): not a message ID")
        }
        self.id = id
        from = try OfficeClient.required("from", in: value, as: path)
        subject = value["subject"]?.string ?? ""
        taken = try OfficeClient.number("taken", in: value, as: path)
        members = try (value["members"]?.array ?? []).map { member in
            let delivery: Delivery? = switch member["state"]?.string {
            case "picked": .picked(at: member["at"]?.uint)
            case "waiting": .waiting
            case "sent-on": .sentOn
            default: nil
            }
            return Member(address: try OfficeClient.required("address", in: member, as: path), delivery: delivery)
        }
    }
}

extension OfficeSession {
    private static let listsPath = "/lists"

    private static func listPath(_ address: String) -> String {
        "\(listsPath)/\(OfficeClient.pathSegment(address: address))"
    }

    /// RP-5 §6.9: the lists that name the user in any of their sets, by address.
    public func lists() async throws -> [MailingList] {
        let path = Self.listsPath
        return try OfficeClient.items("lists", in: try await sendForObject("GET", path), as: path)
            .map { try MailingList($0, as: path) }
    }

    /// RP-5 §6.9: an owner replaces the list's contents whole: read them, change them, and send them
    /// all. Returns the list as it now stands. A refused request changes nothing.
    @discardableResult
    public func replaceList(_ address: String, with contents: MailingList.Contents) async throws -> MailingList {
        let path = Self.listPath(address)
        return try MailingList(try await sendForObject("PUT", path, body: contents.json), as: path)
    }

    /// RP-5 §6.9: for a sender or an owner, the list's messages of the last 30 days, newest first,
    /// and who has each.
    public func listMessages(_ address: String) async throws -> [ListMessage] {
        let path = Self.listPath(address) + "/messages"
        return try OfficeClient.items("messages", in: try await sendForObject("GET", path), as: path)
            .map { try ListMessage($0, as: path) }
    }
}

extension OfficeClient {
    /// An array member of an answer that must be there.
    static func items(_ key: String, in value: JSONValue, as path: String) throws -> [JSONValue] {
        guard let items = value[key]?.array else {
            throw OfficeError.malformedResponse("\(path): no \(key)")
        }
        return items
    }
}
