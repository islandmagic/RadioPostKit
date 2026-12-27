// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation
import Testing
@testable import RadioPostKit

/// RP-5 §6.12 has no vectors. `upstream` was sealed by the reference's own code
/// (`core/api/src/sealing.rs` at RadioPost 2748ab7, `seal_to_devices`), so that opening is not
/// checked against this kit's reading of the text alone.
@Suite("RP-5 §6.12 mail sealed to devices")
struct SealedToDevicesTests {
    private static let plain = Data("Subject: the net tonight\r\n\r\nmeet on 3.590".utf8)

    /// Sealed to the devices of seeds 07… and 08….
    private static let upstream = """
        524144494f504f53542d444556494345532d310a020077524144494f504f53542d4241434b55502d320af4701729839ac215
        038364c4f08795fcaa56e2febf86a12adece71301e77799f85e4e66c9dafe118d45e4bde3f8684da94bd11b5535a773452e7
        4b745a0c7da863f9e00f5b57d36880cb2ce078e106cb7785aee52b1bf5ef6da223a01093182a085ce7fe0077524144494f50
        4f53542d4241434b55502d320adc4db1727f689b53d22110f9c116f30150a765b79097fbbfe26138dc063bf96b3833d90ed6
        385f43b5d0856e7247b2237bc7d38e020cfe5593a2237fc0a9fbf28838fb1c8f86ab86b86dafbb7c0edb6fd67ee7d38bc23f
        d5c708309ab586834fb9980ba31359924ce47a659f1490c9e90c26d7759c03008f4e136537790bb77ffd2e7c244c8ec17610
        c17dca147468721fb7cff49f4736bccab095e43e02bdadfa7188b9f7daf63e76
        """

    private let phone = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 7, count: 32))
    private let laptop = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 8, count: 32))
    private let stranger = try! Ed25519.PrivateKeySigner(seed: Data(repeating: 9, count: 32))

    private func sample() throws -> Data {
        try #require(Data(hexString: Self.upstream.filter { !$0.isWhitespace }))
    }

    /// Seals as the specification says: `devices` are X25519 public keys.
    private func seal(_ plain: Data, to devices: [Data], keyBytes: Int = 32) throws -> Data {
        let content = SymmetricKey(data: Data(repeating: 0x5A, count: 32))
        var sealed = SealedToDevices.line
        sealed.append(UInt8(devices.count))
        for device in devices {
            let fresh = Curve25519.KeyAgreement.PrivateKey()
            let freshPublic = fresh.publicKey.rawRepresentation
            let nonce = ChaChaPoly.Nonce()
            let header = SealedToDevices.SealedKey.line + SealedToDevices.SealedKey.deviceID(of: device) + freshPublic + Data(nonce)
            let key = try SealedToDevices.SealedKey.key(
                ours: fresh, theirs: .init(rawRepresentation: device), fresh: freshPublic, device: device
            )
            let contentBytes = content.withUnsafeBytes { Data($0) }.prefix(keyBytes)
            let box = try ChaChaPoly.seal(contentBytes, using: key, nonce: nonce, authenticating: header)
            let whole = header + box.ciphertext + box.tag
            sealed += Data([UInt8(whole.count >> 8), UInt8(whole.count & 0xFF)]) + whole
        }
        let nonce = ChaChaPoly.Nonce()
        sealed += Data(nonce)
        let box = try ChaChaPoly.seal(plain, using: content, nonce: nonce, authenticating: sealed)
        return sealed + box.ciphertext + box.tag
    }

    private func agreementKey(of device: Ed25519.PrivateKeySigner) throws -> Data {
        try device.keyAgreementKey.publicKey.rawRepresentation
    }

    @Test("what the reference sealed opens on each device, and on no other")
    func opensUpstream() throws {
        let sealed = try sample()
        #expect(try phone.open(sealedToDevices: sealed) == Self.plain)
        #expect(try laptop.open(sealedToDevices: sealed) == Self.plain)
        #expect(throws: SealedToDevicesError.notForThisDevice) { try stranger.open(sealedToDevices: sealed) }
    }

    @Test("a slice of a larger buffer opens the same")
    func slice() throws {
        let padded = Data([1, 2, 3]) + (try sample())
        #expect(try phone.open(sealedToDevices: padded.dropFirst(3)) == Self.plain)
    }

    @Test("what this kit's reading of the text seals opens, an empty message and 32 devices too")
    func sealedHere() throws {
        let one = try agreementKey(of: phone)
        #expect(try phone.open(sealedToDevices: seal(Self.plain, to: [one])) == Self.plain)
        #expect(try phone.open(sealedToDevices: seal(Data(), to: [one])) == Data())
        let others = (0..<31).map { _ in Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation }
        #expect(try phone.open(sealedToDevices: seal(Self.plain, to: others + [one])) == Self.plain)
    }

    @Test("a byte changed anywhere does not open")
    func changed() throws {
        let sealed = try sample()
        for index in sealed.indices {
            var bent = sealed
            bent[index] ^= 1
            #expect(throws: SealedToDevicesError.self, "byte \(index)") { try phone.open(sealedToDevices: bent) }
        }
    }

    @Test("a message cut short anywhere does not open")
    func cutShort() throws {
        let sealed = try sample()
        for count in 0..<sealed.count {
            #expect(throws: SealedToDevicesError.self, "\(count) bytes") {
                try phone.open(sealedToDevices: sealed.prefix(count))
            }
        }
    }

    @Test("no devices, more than 32, or a content key of another length is malformed")
    func malformed() throws {
        let one = try agreementKey(of: phone)
        #expect(throws: SealedToDevicesError.malformed) { try phone.open(sealedToDevices: seal(Self.plain, to: [])) }
        let many = Array(repeating: one, count: 33)
        #expect(throws: SealedToDevicesError.malformed) { try phone.open(sealedToDevices: seal(Self.plain, to: many)) }
        let short = try seal(Self.plain, to: [one], keyBytes: 16)
        #expect(throws: SealedToDevicesError.malformed) { try phone.open(sealedToDevices: short) }
    }

    @Test("a fresh key of low order, which agrees a secret anyone knows, is refused")
    func lowOrder() throws {
        let agreement = try phone.keyAgreementKey
        #expect(throws: (any Error).self) {
            _ = try SealedToDevices.SealedKey.key(
                ours: agreement, theirs: .init(rawRepresentation: Data(count: 32)),
                fresh: Data(count: 32), device: agreement.publicKey.rawRepresentation
            )
        }
    }
}
