// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Signature domain-separation contexts (RP-0 §9.2).
public enum SignatureContext: String, Sendable, Hashable {
    case credential = "RadioPost-credential-v1"
    case session = "RadioPost-session-v1"
    case apiLogin = "RadioPost-api-login-v1"
    case apiEnroll = "RadioPost-api-enroll-v1"
    case apiGateway = "RadioPost-api-gateway-v1"
    case apiApply = "RadioPost-api-apply-v1"
    case applyRadio = "RadioPost-apply-radio-v1"
    case deviceGrant = "RadioPost-device-grant-v1"
    case placement = "RadioPost-placement-v1"

    /// ASCII bytes of the context string.
    public var asciiData: Data {
        Data(rawValue.utf8)
    }

    /// `context || 0x00 || bytes` (RP-0 §5) for plain (non-COSE, non-JWS) signatures.
    public func signedInput(over data: Data) -> Data {
        var out = asciiData
        out.append(0x00)
        out.append(data)
        return out
    }
}
