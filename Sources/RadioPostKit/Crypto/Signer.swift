// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import CryptoKit

/// Ed25519 signing and verification (RP-0 §5).
///
/// CryptoKit may produce hedged (randomized) signatures that verify but do not
/// equal the vectors' deterministic `signature_hex`. Vector replays inject a
/// `Signer` that returns the vector signature after checking the kit's signed input.
public protocol Signer: Sendable {
    var publicKey: Data { get }
    func sign(_ message: Data) throws -> Data
}

public protocol SignatureVerifier: Sendable {
    func verify(signature: Data, over message: Data, publicKey: Data) -> Bool
}

public enum Ed25519 {
    public static let publicKeyCount = 32
    public static let signatureCount = 64
    public static let seedCount = 32

    public struct Verifier: SignatureVerifier {
        public init() {}

        public func verify(signature: Data, over message: Data, publicKey: Data) -> Bool {
            guard publicKey.count == publicKeyCount, signature.count == signatureCount else {
                return false
            }
            do {
                let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
                return key.isValidSignature(signature, for: message)
            } catch {
                return false
            }
        }
    }

    /// A signer that holds a CryptoKit private key derived from a 32-byte seed.
    public struct PrivateKeySigner: Signer {
        private let privateKey: Curve25519.Signing.PrivateKey
        public let publicKey: Data

        public init(seed: Data) throws {
            guard seed.count == seedCount else {
                throw CryptoError.invalidSeed
            }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            self.privateKey = key
            self.publicKey = key.publicKey.rawRepresentation
        }

        public func sign(_ message: Data) throws -> Data {
            try privateKey.signature(for: message)
        }

        /// The device's X25519 private key (RP-5 §6.12): the Ed25519 secret scalar, the first 32
        /// bytes of SHA-512 of the seed, clamped (RFC 8032 §5.1.5). It opens what is sealed to the
        /// device, and stays inside the kit.
        var keyAgreementKey: Curve25519.KeyAgreement.PrivateKey {
            get throws {
                var scalar = Data(SHA512.hash(data: privateKey.rawRepresentation).prefix(Ed25519.seedCount))
                scalar[0] &= 0xF8
                scalar[31] &= 0x7F
                scalar[31] |= 0x40
                return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: scalar)
            }
        }
    }

    /// Signs with a context (RP-0 §5 plain form).
    public static func sign(
        context: SignatureContext,
        data: Data,
        signer: Signer
    ) throws -> Data {
        try signer.sign(context.signedInput(over: data))
    }

    public static func verify(
        context: SignatureContext,
        data: Data,
        signature: Data,
        publicKey: Data,
        verifier: SignatureVerifier = Verifier()
    ) -> Bool {
        verifier.verify(
            signature: signature,
            over: context.signedInput(over: data),
            publicKey: publicKey
        )
    }
}

public enum CryptoError: Error, Equatable, Sendable {
    case invalidSeed
    case invalidPublicKey
    case invalidSignature
    case coseMalformed
    case jwsMalformed
    case jwsSignatureInvalid
}
