// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A session statement (RP-1 §6), time form or challenge form.
public struct SessionStatement: Sendable, Hashable {
    public static let timeWindow: UInt64 = 600
    public static let replayWindow: UInt64 = 1_200

    public var address: String
    public var operatorCallsign: String
    public var gateway: String
    public var time: UInt64?
    public var nonce: Data?
    public var messages: [Data]
    public var challenge: Data?

    public enum Form: Sendable {
        case time
        case challenge
    }

    public var form: Form {
        challenge == nil ? .time : .challenge
    }

    public init(
        address: String,
        operatorCallsign: String,
        gateway: String,
        messages: [Data],
        time: UInt64? = nil,
        nonce: Data? = nil,
        challenge: Data? = nil
    ) {
        self.address = address
        self.operatorCallsign = operatorCallsign
        self.gateway = gateway
        self.messages = messages
        self.time = time
        self.nonce = nonce
        self.challenge = challenge
    }

    public var cbor: CBORValue {
        var map: [CBORValue: CBORValue] = [
            1: .text(address),
            2: .text(operatorCallsign),
            3: .text(gateway),
            6: .array(messages.map { .bytes($0) }),
        ]
        if let challenge {
            map[7] = .bytes(challenge)
        } else {
            if let time { map[4] = .unsigned(time) }
            if let nonce { map[5] = .bytes(nonce) }
        }
        return .map(map)
    }

    public var encoded: Data {
        CBOR.encode(cbor)
    }

    public static func decode(_ data: Data) throws -> SessionStatement {
        let value = try CBOR.decode(data)
        guard case .map(let map) = value,
              let address = map[1]?.stringValue,
              let op = map[2]?.stringValue,
              let gateway = map[3]?.stringValue,
              case .array(let messageValues) = map[6]
        else {
            throw CBORError("malformed statement")
        }
        let messages = messageValues.compactMap(\.dataValue)
        guard messages.count == messageValues.count else {
            throw CBORError("malformed statement messages")
        }
        return SessionStatement(
            address: address,
            operatorCallsign: op,
            gateway: gateway,
            messages: messages,
            time: map[4]?.uint,
            nonce: map[5]?.dataValue,
            challenge: map[7]?.dataValue
        )
    }

    public enum VerifierRole: String, Sendable {
        case gateway
        case client
    }

    /// RP-1 §6.3 steps 2–6 (and §6.5 when `sentNonce` is set). Credential already verified.
    public func verify(
        signature: Data,
        credentialBody: Credential.Body,
        me: String,
        now: UInt64,
        challenge: Data? = nil,
        seen: [(address: String, nonce: Data)] = [],
        sentNonce: Data? = nil,
        verifierRole: VerifierRole = .gateway,
        verifier: SignatureVerifier = Ed25519.Verifier()
    ) -> ErrorCode? {
        // Step 2: the same address by RP-0 §6.2, so one written in lowercase stands under a
        // credential issued with capitals.
        if !Address.same(address, credentialBody.address)
            || !Callsign.basesEqual(operatorCallsign, credentialBody.operatorCallsign) {
            return .notAuthorized
        }
        // Step 3
        let named: Bool
        switch verifierRole {
        case .gateway:
            named = gateway == me
        case .client:
            named = Callsign.basesEqual(gateway, me)
        }
        guard named else { return .notAuthorized }

        // Step 4
        guard Ed25519.verify(
            context: .session,
            data: encoded,
            signature: signature,
            publicKey: credentialBody.devicePublicKey,
            verifier: verifier
        ) else {
            return .signatureInvalid
        }

        // §6.5 called-station form
        if let sentNonce {
            if self.challenge != nil { return .signatureInvalid }
            return self.nonce == sentNonce ? nil : .signatureInvalid
        }

        // Step 6 challenge form
        if let ownChallenge = self.challenge {
            return ownChallenge == challenge ? nil : .signatureInvalid
        }

        // Step 5 time form
        guard let time, let nonce else { return .signatureInvalid }
        let skew = time > now ? time - now : now - time
        if skew > Self.timeWindow {
            return .timeSkew
        }
        if seen.contains(where: { Address.same($0.address, address) && $0.nonce == nonce }) {
            return .timeSkew
        }
        return nil
    }
}
