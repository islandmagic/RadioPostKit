// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// JWS compact serialisation with EdDSA (RP-0 §5). No RadioPost context.
public enum JWS {
    public enum Verdict: Equatable, Sendable {
        case ok(payload: Data)
        case malformed
        case signatureInvalid
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    public static func base64URLDecode(_ text: String) -> Data? {
        guard text.unicodeScalars.allSatisfy({
            ("A"..."Z").contains($0) || ("a"..."z").contains($0)
                || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }) else {
            return nil
        }
        if text.count % 4 == 1 { return nil }
        var padded = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 {
            padded.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: padded)
    }

    public static func sign(
        payload: Data,
        signer: Signer,
        header: [String: Any]? = nil
    ) throws -> String {
        let keyID = KeyID.of(publicKey: signer.publicKey)
        let headerObject = header ?? ["alg": "EdDSA", "kid": keyID.hex]
        let headerJSON = try JSONSerialization.data(withJSONObject: headerObject, options: [.sortedKeys])
        // Compact JSON without spaces; sortedKeys is stable for tests.
        let compactHeader = compactJSON(headerJSON)
        let signingInput = base64URLEncode(compactHeader) + "." + base64URLEncode(payload)
        let signature = try signer.sign(Data(signingInput.utf8))
        return signingInput + "." + base64URLEncode(signature)
    }

    /// Verify a JWS. `keys` maps kid hex → 32-byte public key (RP-1 §7.2).
    public static func verify(
        _ jws: String,
        keys: [String: Data],
        verifier: SignatureVerifier = Ed25519.Verifier()
    ) -> Verdict {
        let parts = jws.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return .malformed }
        guard let headerBytes = base64URLDecode(parts[0]),
              let payload = base64URLDecode(parts[1]),
              let signature = base64URLDecode(parts[2])
        else {
            return .malformed
        }
        guard let headerObj = try? JSONSerialization.jsonObject(with: headerBytes) as? [String: Any],
              (try? JSONSerialization.jsonObject(with: payload)) is [String: Any]
        else {
            return .malformed
        }
        guard headerObj["alg"] as? String == "EdDSA", headerObj["crit"] == nil else {
            return .signatureInvalid
        }
        guard let kid = headerObj["kid"] as? String, let publicKey = keys[kid] else {
            return .signatureInvalid
        }
        let signingInput = Data((parts[0] + "." + parts[1]).utf8)
        guard verifier.verify(signature: signature, over: signingInput, publicKey: publicKey) else {
            return .signatureInvalid
        }
        return .ok(payload: payload)
    }

    /// RP-1 §7.2: keys in DNS, plus those an info document signed by a DNS key lists.
    public static func acceptedKeys(
        dns: [String: Data],
        infoJWS: String?,
        verifier: SignatureVerifier = Ed25519.Verifier()
    ) -> [String: Data] {
        var keys = dns
        guard let infoJWS else { return keys }
        let result = verify(infoJWS, keys: dns, verifier: verifier)
        guard case .ok(let payload) = result,
              let document = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let listed = document["keys"] as? [[String: Any]]
        else {
            return keys
        }
        for entry in listed {
            guard let kid = entry["kid"] as? String,
                  let publicB64 = entry["public"] as? String,
                  let publicKey = base64URLDecode(publicB64),
                  publicKey.count == Ed25519.publicKeyCount,
                  KeyID.of(publicKey: publicKey).hex == kid
            else {
                continue
            }
            keys[kid] = publicKey
        }
        return keys
    }

    private static func compactJSON(_ data: Data) -> Data {
        // Re-encode without whitespace if needed.
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let compact = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        else {
            return data
        }
        return compact
    }
}
