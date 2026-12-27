// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A role mailbox the user is a trustee of (RP-5 §6.13), such as a shelter's: an account with a
/// credential for each volunteer who may use it.
public struct RoleMailbox: Sendable, Hashable {
    /// A volunteer's credential for the mailbox.
    public struct IssuedCredential: Sendable, Hashable {
        public var serial: UInt64
        public var operatorCallsign: String
        /// The device's public key.
        public var device: Data
        public var flags: CredentialFlags
        public var expires: UInt64
        public var isRevoked: Bool
    }

    /// An enrollment code neither used nor expired. The code itself shows only when it is made.
    public struct OutstandingCode: Sendable, Hashable {
        public var operatorCallsign: String
        public var expires: UInt64
    }

    public var address: String
    /// The account's display name, when it has one.
    public var name: String?
    public var trustees: [String]
    public var credentials: [IssuedCredential]
    public var codes: [OutstandingCode]

    init(_ value: JSONValue, as path: String) throws {
        address = try OfficeClient.required("address", in: value, as: path)
        name = value["name"]?.string
        trustees = value["trustees"]?.strings ?? []
        credentials = try OfficeClient.items("credentials", in: value, as: path).map { entry in
            guard let device = JWS.base64URLDecode(try OfficeClient.required("device", in: entry, as: path)) else {
                throw OfficeError.malformedResponse("\(path): device is not base64url")
            }
            guard let isRevoked = entry["revoked"]?.bool else {
                throw OfficeError.malformedResponse("\(path): no revoked")
            }
            return IssuedCredential(
                serial: try OfficeClient.number("serial", in: entry, as: path),
                operatorCallsign: try OfficeClient.required("operator", in: entry, as: path),
                device: device,
                flags: CredentialFlags(rawValue: try OfficeClient.number("flags", in: entry, as: path)),
                expires: try OfficeClient.number("expires", in: entry, as: path),
                isRevoked: isRevoked
            )
        }
        codes = try OfficeClient.items("codes", in: value, as: path).map { entry in
            OutstandingCode(
                operatorCallsign: try OfficeClient.required("operator", in: entry, as: path),
                expires: try OfficeClient.number("expires", in: entry, as: path)
            )
        }
    }
}

/// An enrollment code a trustee made for a volunteer (RP-5 §6.13), who enrolls with it (§6.1). It is
/// a secret, and shown this once: never log it.
public struct EnrollmentCode: Sendable, Hashable {
    public var code: String
    public var address: String
    public var operatorCallsign: String
    public var flags: CredentialFlags
    public var expires: UInt64
}

extension EnrollmentCode: CustomStringConvertible, CustomDebugStringConvertible {
    /// Without the code itself.
    public var description: String { "EnrollmentCode(for: \(operatorCallsign), expires: \(expires))" }
    public var debugDescription: String { description }
}

extension OfficeSession {
    private static let rolesPath = "/roles"

    private static func rolePath(_ address: String, _ action: String) -> String {
        "\(rolesPath)/\(OfficeClient.pathSegment(address: address))/\(action)"
    }

    /// RP-5 §6.13: the role mailboxes the user is a trustee of, by address; none when there are none.
    public func roles() async throws -> [RoleMailbox] {
        let path = Self.rolesPath
        return try OfficeClient.items("roles", in: try await sendForObject("GET", path), as: path)
            .map { try RoleMailbox($0, as: path) }
    }

    /// RP-5 §6.13: makes a code with which a volunteer enrolls for the role mailbox.
    public func makeRoleCode(_ address: String, operatorCallsign: String) async throws -> EnrollmentCode {
        let path = Self.rolePath(address, "codes")
        let answer = try await sendForObject("POST", path, body: ["operator": .string(operatorCallsign)])
        return EnrollmentCode(
            code: try OfficeClient.required("code", in: answer, as: path),
            address: try OfficeClient.required("address", in: answer, as: path),
            operatorCallsign: try OfficeClient.required("operator", in: answer, as: path),
            flags: CredentialFlags(rawValue: try OfficeClient.number("flags", in: answer, as: path)),
            expires: try OfficeClient.number("expires", in: answer, as: path)
        )
    }

    /// RP-5 §6.13: revokes every credential a volunteer has for the role mailbox, and drops their
    /// unused codes. Returns the serials revoked: none when there were none.
    @discardableResult
    public func revokeRole(_ address: String, operatorCallsign: String) async throws -> [UInt64] {
        let path = Self.rolePath(address, "revoke")
        let answer = try await sendForObject("POST", path, body: ["operator": .string(operatorCallsign)])
        let revoked = try OfficeClient.items("revoked", in: answer, as: path)
        let serials = revoked.compactMap(\.uint)
        guard serials.count == revoked.count else {
            throw OfficeError.malformedResponse("\(path): a serial is not a number")
        }
        return serials
    }
}
