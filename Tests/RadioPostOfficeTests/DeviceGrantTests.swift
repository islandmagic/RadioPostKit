// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 §6.10 device grants (vectors/api.json)")
struct DeviceGrantTests {
    private struct Vector {
        let entry: [String: Any]
        let grant: DeviceGrant

        init() throws {
            let root = try VectorLoader.json(named: "api") as! [String: Any]
            entry = root["grant"] as! [String: Any]
            grant = try #require(DeviceGrant(text: entry["grant"] as! String))
        }

        func bytes(_ key: String) throws -> Data {
            try #require(Data(hexString: entry[key] as! String))
        }
    }

    @Test("a grant reads, and writes back to the same bytes")
    func reads() throws {
        let vector = try Vector()
        let grant = vector.grant
        #expect(grant.baseURL == vector.entry["base_url"] as? String)
        #expect(grant.expires == UInt64(vector.entry["expires"] as! Int))
        #expect(grant.id == (try vector.bytes("id_hex")))
        #expect(grant.body == (try vector.bytes("body_hex")))
        #expect(SignatureContext.deviceGrant.signedInput(over: grant.body) == (try vector.bytes("signed_input_hex")))
        #expect(grant.bytes == (try vector.bytes("grant_hex")))
        #expect(grant.text == vector.entry["grant"] as? String)
        #expect(grant.isSignedByItsDevice)
    }

    @Test("a grant made from the same parts is the vector's")
    func makes() throws {
        let vector = try Vector()
        let grant = vector.grant
        let signer = ReplaySigner(publicKey: grant.credential.body.devicePublicKey, signatures: [grant.signature])
        let made = try DeviceGrant.make(
            credential: grant.credential, baseURL: grant.baseURL, signer: signer, id: grant.id, expires: grant.expires
        )
        #expect(made == grant)
    }

    @Test("the new device signs the grant's text and the base URL (RP-5 §6.1)")
    func enrollSignature() throws {
        let vector = try Vector()
        let data = APISignatures.enrollData(code: vector.grant.text, baseURL: vector.grant.baseURL)
        #expect(SignatureContext.apiEnroll.signedInput(over: data) == (try vector.bytes("enroll_signed_input_hex")))
        #expect(Ed25519.verify(
            context: .apiEnroll,
            data: data,
            signature: try vector.bytes("enroll_signature_hex"),
            publicKey: try vector.bytes("device_public_hex")
        ))
    }

    @Test("a new grant lasts as long as asked, an hour at most, and no two are the same")
    func fresh() throws {
        let vector = try Vector()
        let signer = try OfficeWorld().signer(label: "device:facundo")
        let credential = vector.grant.credential
        func make(lifetime: UInt64) throws -> DeviceGrant {
            try DeviceGrant.make(
                credential: credential, baseURL: radiopostAPI, signer: signer, now: 1000, lifetime: lifetime
            )
        }
        let grant = try make(lifetime: 600)
        #expect(grant.expires == 1600)
        #expect(grant.isSignedByItsDevice)
        #expect(grant.id != (try make(lifetime: 600)).id)
        #expect(throws: DeviceGrantError.lifetime) { _ = try make(lifetime: 3601) }
        #expect(throws: DeviceGrantError.lifetime) { _ = try make(lifetime: 0) }
    }

    @Test("neither another device nor a gateway's credential makes one")
    func refused() throws {
        let world = try OfficeWorld()
        let credential = try Vector().grant.credential
        let other = try world.signer(label: "device:facundo-phone")
        #expect(throws: DeviceGrantError.notTheDeviceKey) {
            _ = try DeviceGrant.make(credential: credential, baseURL: radiopostAPI, signer: other, now: 0)
        }
        var body = credential.body
        body.flags.insert(.gateway)
        let device = try world.signer(label: "device:facundo")
        let gateway = try Credential.issue(body: body, signer: device)
        #expect(throws: DeviceGrantError.gatewayCredential) {
            _ = try DeviceGrant.make(credential: gateway, baseURL: radiopostAPI, signer: device, now: 0)
        }
    }

    @Test("the grant is a secret: its description does not show it")
    func description() throws {
        let grant = try Vector().grant
        #expect("\(grant)" == "DeviceGrant(expires: \(grant.expires))")
        #expect(String(reflecting: grant) == "\(grant)")
    }

    @Test("a grant for another post office is not sent")
    func anotherPostOffice() async throws {
        let transport = ReplayTransport([])
        let client = OfficeClient(baseURL: hampostAPI, transport: transport)
        let grant = try Vector().grant
        let signer = try OfficeWorld().signer(label: "device:facundo-phone")
        await #expect(throws: OfficeError.self) { _ = try await client.enroll(grant: grant, signer: signer) }
        #expect(await transport.mismatches.isEmpty)
    }
}
