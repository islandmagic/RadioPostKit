// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// What each API signature covers, and the signature itself (RP-0 §9.2, RP-5 §3.2, §6.1, §6.4,
/// §6.7; vectors/api.json). Each is made with its own context, so none can be taken for another.
public enum APISignatures {
    private static let lineFeed = Data([0x0A])

    /// RP-5 §3.2: the 32 nonce bytes, then the base URL.
    public static func loginData(nonce: Data, baseURL: String) -> Data {
        nonce + Data(baseURL.utf8)
    }

    /// RP-5 §6.1: the code, or the text of a device grant (§6.10), then the base URL.
    public static func enrollData(code: String, baseURL: String) -> Data {
        Data(code.utf8) + Data(baseURL.utf8)
    }

    /// RP-5 §6.4: the record's callsign, then the base URL.
    public static func gatewayData(callsign: String, baseURL: String) -> Data {
        Data(callsign.utf8) + Data(baseURL.utf8)
    }

    /// RP-5 §6.7: `address`, a line feed, `operator`, a line feed, then the base URL.
    public static func applyData(address: String, operatorCallsign: String, baseURL: String) -> Data {
        Data(address.utf8) + lineFeed + Data(operatorCallsign.utf8) + lineFeed + Data(baseURL.utf8)
    }

    public static func login(nonce: Data, baseURL: String, signer: Signer) throws -> Data {
        try Ed25519.sign(context: .apiLogin, data: loginData(nonce: nonce, baseURL: baseURL), signer: signer)
    }

    public static func enroll(code: String, baseURL: String, signer: Signer) throws -> Data {
        try Ed25519.sign(context: .apiEnroll, data: enrollData(code: code, baseURL: baseURL), signer: signer)
    }

    public static func gateway(callsign: String, baseURL: String, signer: Signer) throws -> Data {
        try Ed25519.sign(context: .apiGateway, data: gatewayData(callsign: callsign, baseURL: baseURL), signer: signer)
    }

    public static func apply(
        address: String,
        operatorCallsign: String,
        baseURL: String,
        signer: Signer
    ) throws -> Data {
        try Ed25519.sign(
            context: .apiApply,
            data: applyData(address: address, operatorCallsign: operatorCallsign, baseURL: baseURL),
            signer: signer
        )
    }
}
