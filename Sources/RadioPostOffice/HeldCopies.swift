// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// Whether copies of the user's recent mail are kept at another post office, the holder
/// (RP-5 §6.12), as their own post office says.
public struct HeldCopiesChoice: Sendable, Hashable {
    public enum State: String, Sendable, Hashable {
        /// Not chosen.
        case off
        /// The holder's last request took the account.
        case on
        /// Chosen, and not yet asked for.
        case waiting
        /// Chosen, but past the holder's room.
        case refused
        /// The operators named no holder.
        case unavailable
    }

    /// The holder's domain; `nil` when the operators named none.
    public var holder: String?
    /// The base URL of the holder's API. Keep it: it is needed when the user's own post office
    /// cannot be reached.
    public var holderAPI: String?
    /// What the user chose.
    public var isOn: Bool
    /// `nil` for a state this kit does not know.
    public var state: State?
    public var keepDays: UInt64?
    public var keepMegabytes: UInt64?
    /// When the holder last asked.
    public var askedAt: UInt64?

    init(_ value: JSONValue, as path: String) throws {
        guard let isOn = value["on"]?.bool else { throw OfficeError.malformedResponse("\(path): no on") }
        self.isOn = isOn
        holder = value["holder"]?.string
        holderAPI = value["holder_api"]?.string
        state = value["state"]?.string.flatMap(State.init(rawValue:))
        keepDays = value["keep_days"]?.uint
        keepMegabytes = value["keep_mb"]?.uint
        askedAt = value["asked_at"]?.uint
    }
}

/// What a holder keeps for the user (RP-5 §6.12).
public struct HeldCopies: Sendable, Hashable {
    /// An email, sealed to the user's devices: the holder cannot read it.
    public struct Copy: Sendable, Hashable {
        /// Hex of the first 12 bytes of SHA-256 of its `Message-ID`.
        public var id: String
        public var received: UInt64
        /// The email's size.
        public var bytes: UInt64?
        public var sealed: Data

        /// The email as it was received, opened with the device's key. Reading it as an email is the
        /// program's part.
        public func open(with device: Ed25519.PrivateKeySigner) throws(SealedToDevicesError) -> Data {
            try device.open(sealedToDevices: sealed)
        }

        init(_ value: JSONValue, as path: String) throws {
            id = try OfficeClient.required("id", in: value, as: path)
            received = try OfficeClient.number("received", in: value, as: path)
            bytes = value["bytes"]?.uint
            guard let sealed = JWS.base64URLDecode(try OfficeClient.required("sealed", in: value, as: path)) else {
                throw OfficeError.malformedResponse("\(path): sealed is not base64url")
            }
            self.sealed = sealed
        }
    }

    /// The user's own post office.
    public var home: String
    /// When it last answered the holder: nothing later is here.
    public var answeredAt: UInt64?
    /// Oldest first.
    public var messages: [Copy]
}

extension OfficeSession {
    private static let heldCopiesPath = "/held-copies"

    /// RP-5 §6.12, at the user's own post office: `nil` when it does not offer held copies.
    public func heldCopiesChoice() async throws -> HeldCopiesChoice? {
        let path = Self.heldCopiesPath
        do {
            return try HeldCopiesChoice(try await sendForObject("GET", path), as: path)
        } catch OfficeError.problem(let problem) where problem.status == 404 {
            return nil
        }
    }

    /// RP-5 §6.12, at the user's own post office: chooses to have copies held, or not. A user may
    /// choose before the operators have named a holder.
    @discardableResult
    public func chooseHeldCopies(_ on: Bool) async throws -> HeldCopiesChoice {
        let path = Self.heldCopiesPath
        return try HeldCopiesChoice(try await sendForObject("PUT", path, body: ["on": .bool(on)]), as: path)
    }

    /// RP-5 §6.12, at the holder, logged in there with the credential the user's own post office
    /// issued: the copies it keeps; `nil` when it keeps none for the user, or did not learn of this
    /// device at its last request.
    public func heldCopies() async throws -> HeldCopies? {
        let path = Self.heldCopiesPath + "/held"
        let answer: JSONValue
        do {
            answer = try await sendForObject("GET", path)
        } catch OfficeError.problem(let problem) where problem.status == 404 {
            return nil
        }
        return HeldCopies(
            home: try OfficeClient.required("home", in: answer, as: path),
            answeredAt: answer["answered_at"]?.uint,
            messages: try OfficeClient.items("messages", in: answer, as: path).map { try HeldCopies.Copy($0, as: path) }
        )
    }
}
