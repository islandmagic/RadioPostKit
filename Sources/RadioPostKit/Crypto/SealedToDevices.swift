// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation

/// Why something sealed to a user's devices did not open (RP-5 §6.12).
public enum SealedToDevicesError: Error, Sendable, Hashable {
    /// Not in this form, or cut short.
    case malformed
    /// Sealed to other devices than this one.
    case notForThisDevice
    /// It does not check: changed since it was sealed.
    case damaged
}

/// A message sealed to an account's devices (RP-5 §6.12): in order, a line, the number of devices,
/// the content key sealed to each, a nonce, and the message under ChaCha20-Poly1305 with everything
/// before it as associated data.
enum SealedToDevices {
    static let line = Data("RADIOPOST-DEVICES-1\n".utf8)
    static let deviceCounts = 1...32
    static let lengthByteCount = 2
    static let nonceByteCount = 12
    static let tagByteCount = 16

    /// The content key sealed to one device: a line, the first 8 bytes of SHA-256 of the device's
    /// X25519 public key, a fresh X25519 public key, a nonce, and the key under ChaCha20-Poly1305.
    enum SealedKey {
        static let line = Data("RADIOPOST-BACKUP-2\n".utf8)
        static let deviceIDByteCount = 8
        static let publicKeyByteCount = 32
        static let contentKeyByteCount = 32
        static let info = Data("radiopost sealed file 1".utf8)

        static func deviceID(of publicKey: Data) -> Data {
            Data(SHA256.hash(data: publicKey).prefix(deviceIDByteCount))
        }

        /// The device's own and the other X25519 key agree the secret; both public keys salt it.
        static func key(
            ours: Curve25519.KeyAgreement.PrivateKey,
            theirs: Curve25519.KeyAgreement.PublicKey,
            fresh: Data,
            device: Data
        ) throws -> SymmetricKey {
            let shared = try ours.sharedSecretFromKeyAgreement(with: theirs)
            // A public key of low order agrees a secret anyone knows: all zeros (RFC 7748 §6.1).
            let isUsable = shared.withUnsafeBytes { $0.contains { $0 != 0 } }
            guard isUsable else { throw SealedToDevicesError.damaged }
            return shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: fresh + device, sharedInfo: info, outputByteCount: contentKeyByteCount
            )
        }
    }

    /// Reads bytes in order, never past the end.
    struct Reader {
        private let bytes: Data
        private(set) var position = 0

        init(_ bytes: Data) {
            self.bytes = Data(bytes)
        }

        var read: Data { bytes.prefix(position) }
        var remaining: Int { bytes.count - position }

        mutating func take(_ count: Int) throws(SealedToDevicesError) -> Data {
            guard count >= 0, count <= remaining else { throw .malformed }
            defer { position += count }
            return Data(bytes[position..<position + count])
        }

        mutating func expect(_ line: Data) throws(SealedToDevicesError) {
            guard try take(line.count) == line else { throw .malformed }
        }

        /// A nonce, then what is sealed to the end, under `key` with everything before as
        /// associated data.
        mutating func open(with key: SymmetricKey) throws(SealedToDevicesError) -> Data {
            let nonce = try take(nonceByteCount)
            let associated = read
            guard remaining >= tagByteCount else { throw .malformed }
            let sealed = try take(remaining)
            do {
                let box = try ChaChaPoly.SealedBox(
                    nonce: ChaChaPoly.Nonce(data: nonce),
                    ciphertext: sealed.dropLast(tagByteCount),
                    tag: sealed.suffix(tagByteCount)
                )
                return try ChaChaPoly.open(box, using: key, authenticating: associated)
            } catch {
                throw .damaged
            }
        }
    }
}

extension Ed25519.PrivateKeySigner {
    /// Opens what was sealed to this device among others (RP-5 §6.12), such as an email a holder
    /// keeps.
    public func open(sealedToDevices sealed: Data) throws(SealedToDevicesError) -> Data {
        var reader = SealedToDevices.Reader(sealed)
        try reader.expect(SealedToDevices.line)
        let count = Int(try reader.take(1)[0])
        guard SealedToDevices.deviceCounts.contains(count) else { throw .malformed }

        let agreement: Curve25519.KeyAgreement.PrivateKey
        do { agreement = try keyAgreementKey } catch { throw .damaged }
        let mine = SealedToDevices.SealedKey.deviceID(of: agreement.publicKey.rawRepresentation)
        var contentKey: SymmetricKey?
        for _ in 0..<count {
            let length = try reader.take(SealedToDevices.lengthByteCount)
            let sealedKey = try reader.take(Int(length[0]) << 8 | Int(length[1]))
            if contentKey == nil {
                contentKey = try Self.contentKey(in: sealedKey, for: mine, agreement: agreement)
            }
        }
        guard let contentKey else { throw .notForThisDevice }
        return try reader.open(with: contentKey)
    }

    /// The content key, or `nil` when `sealedKey` is another device's.
    private static func contentKey(
        in sealedKey: Data,
        for deviceID: Data,
        agreement: Curve25519.KeyAgreement.PrivateKey
    ) throws(SealedToDevicesError) -> SymmetricKey? {
        typealias SealedKey = SealedToDevices.SealedKey
        var reader = SealedToDevices.Reader(sealedKey)
        try reader.expect(SealedKey.line)
        guard try reader.take(SealedKey.deviceIDByteCount) == deviceID else { return nil }
        let fresh = try reader.take(SealedKey.publicKeyByteCount)
        let key: SymmetricKey
        do {
            key = try SealedKey.key(
                ours: agreement,
                theirs: Curve25519.KeyAgreement.PublicKey(rawRepresentation: fresh),
                fresh: fresh,
                device: agreement.publicKey.rawRepresentation
            )
        } catch {
            throw .damaged
        }
        let content = try reader.open(with: key)
        guard content.count == SealedKey.contentKeyByteCount else { throw .malformed }
        return SymmetricKey(data: content)
    }
}
