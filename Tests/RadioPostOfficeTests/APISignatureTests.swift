// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-5 API signatures (vectors/api.json)")
struct APISignatureTests {
    private struct Case {
        let name: String
        let context: SignatureContext
        let baseURL: String
        let data: Data
        let publicKey: Data
        let signedInput: Data
        let signature: Data
    }

    private func cases() throws -> [Case] {
        let root = try VectorLoader.json(named: "api") as! [String: Any]
        func hex(_ entry: [String: Any], _ key: String) throws -> Data {
            try #require(Data(hexString: entry[key] as! String))
        }
        let login = root["login"] as! [String: Any]
        let credentialBytes = try hex(login, "credential_hex")
        let credential = try #require(Credential(bytes: credentialBytes))
        let loginBase = login["base_url"] as! String
        let enroll = root["enroll"] as! [String: Any]
        let gateway = root["register_gateway"] as! [String: Any]
        let apply = root["apply"] as! [String: Any]
        return [
            Case(
                name: "login", context: .apiLogin, baseURL: loginBase,
                data: APISignatures.loginData(nonce: try hex(login, "nonce_hex"), baseURL: loginBase),
                publicKey: credential.body.devicePublicKey,
                signedInput: try hex(login, "signed_input_hex"), signature: try hex(login, "signature_hex")
            ),
            Case(
                name: "enroll", context: .apiEnroll, baseURL: enroll["base_url"] as! String,
                data: APISignatures.enrollData(code: enroll["code"] as! String, baseURL: enroll["base_url"] as! String),
                publicKey: try hex(enroll, "device_public_hex"),
                signedInput: try hex(enroll, "signed_input_hex"), signature: try hex(enroll, "signature_hex")
            ),
            Case(
                name: "register_gateway", context: .apiGateway, baseURL: gateway["base_url"] as! String,
                data: APISignatures.gatewayData(callsign: gateway["callsign"] as! String, baseURL: gateway["base_url"] as! String),
                publicKey: try hex(gateway, "device_public_hex"),
                signedInput: try hex(gateway, "signed_input_hex"), signature: try hex(gateway, "signature_hex")
            ),
            Case(
                name: "apply", context: .apiApply, baseURL: apply["base_url"] as! String,
                data: APISignatures.applyData(
                    address: apply["address"] as! String,
                    operatorCallsign: apply["operator"] as! String,
                    baseURL: apply["base_url"] as! String
                ),
                publicKey: try hex(apply, "device_public_hex"),
                signedInput: try hex(apply, "signed_input_hex"), signature: try hex(apply, "signature_hex")
            ),
        ]
    }

    @Test("the signed input is context, a zero byte, then what RP-5 says")
    func signedInput() throws {
        for item in try cases() {
            #expect(item.context.signedInput(over: item.data) == item.signedInput, Comment(rawValue: item.name))
        }
    }

    @Test("the vector's signature verifies over that input with the device key")
    func signatureVerifies() throws {
        for item in try cases() {
            #expect(
                Ed25519.verify(context: item.context, data: item.data, signature: item.signature, publicKey: item.publicKey),
                Comment(rawValue: item.name)
            )
        }
    }

    @Test("a signer signs exactly that input")
    func signsTheInput() throws {
        let root = try VectorLoader.json(named: "api") as! [String: Any]
        let apply = root["apply"] as! [String: Any]
        let enroll = root["enroll"] as! [String: Any]
        let gateway = root["register_gateway"] as! [String: Any]
        let login = root["login"] as! [String: Any]
        let credentialBytes = try #require(Data(hexString: login["credential_hex"] as! String))
        let credential = try #require(Credential(bytes: credentialBytes))
        let world = try OfficeWorld()

        func signer(_ entry: [String: Any], publicKey: Data) throws -> ReplaySigner {
            world.replaySigner(
                forPublicKey: publicKey,
                signature: try #require(Data(hexString: entry["signature_hex"] as! String))
            )
        }
        let loginSignature = try APISignatures.login(
            nonce: try #require(Data(hexString: login["nonce_hex"] as! String)),
            baseURL: login["base_url"] as! String,
            signer: try signer(login, publicKey: credential.body.devicePublicKey)
        )
        #expect(loginSignature.lowercaseHex == login["signature_hex"] as! String)

        let enrollKey = try #require(Data(hexString: enroll["device_public_hex"] as! String))
        let enrollSignature = try APISignatures.enroll(
            code: enroll["code"] as! String,
            baseURL: enroll["base_url"] as! String,
            signer: try signer(enroll, publicKey: enrollKey)
        )
        #expect(enrollSignature.lowercaseHex == enroll["signature_hex"] as! String)

        let gatewayKey = try #require(Data(hexString: gateway["device_public_hex"] as! String))
        let gatewaySignature = try APISignatures.gateway(
            callsign: gateway["callsign"] as! String,
            baseURL: gateway["base_url"] as! String,
            signer: try signer(gateway, publicKey: gatewayKey)
        )
        #expect(gatewaySignature.lowercaseHex == gateway["signature_hex"] as! String)

        let applyKey = try #require(Data(hexString: apply["device_public_hex"] as! String))
        let applySignature = try APISignatures.apply(
            address: apply["address"] as! String,
            operatorCallsign: apply["operator"] as! String,
            baseURL: apply["base_url"] as! String,
            signer: try signer(apply, publicKey: applyKey)
        )
        #expect(applySignature.lowercaseHex == apply["signature_hex"] as! String)
    }

    @Test("a signature does not verify under another context or another base URL (RP-0 §5)")
    func contextsAreSeparate() throws {
        let enroll = (try VectorLoader.json(named: "api") as! [String: Any])["enroll"] as! [String: Any]
        let publicKey = try #require(Data(hexString: enroll["device_public_hex"] as! String))
        let signature = try #require(Data(hexString: enroll["signature_hex"] as! String))
        let baseURL = enroll["base_url"] as! String
        let code = enroll["code"] as! String
        // The same bytes under apply's context, and the enrollment under another spelling of the URL.
        #expect(!Ed25519.verify(
            context: .apiApply, data: APISignatures.enrollData(code: code, baseURL: baseURL),
            signature: signature, publicKey: publicKey
        ))
        #expect(!Ed25519.verify(
            context: .apiEnroll, data: APISignatures.enrollData(code: code, baseURL: baseURL + "/"),
            signature: signature, publicKey: publicKey
        ))
    }

    @Test("a real signer's enrollment signature verifies")
    func realSigner() throws {
        let signer = try OfficeWorld().signer(label: "device:facundo-tablet")
        let signature = try APISignatures.enroll(code: "7Q4F-AZ9K", baseURL: radiopostAPI, signer: signer)
        #expect(Ed25519.verify(
            context: .apiEnroll,
            data: APISignatures.enrollData(code: "7Q4F-AZ9K", baseURL: radiopostAPI),
            signature: signature,
            publicKey: signer.publicKey
        ))
    }
}
