// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Untagged COSE_Sign1 with Ed25519 (RP-0 §5).
///
/// ```
/// object = [ protected, {}, payload, signature ]
/// protected = bstr .cbor { 1: -19, 4: kid }
/// ```
///
/// The signature is over COSE's `Sig_structure`:
/// `["Signature1", protected, context_ascii, payload]`, deterministically encoded.
public enum COSESign1 {
    public static let algorithmEd25519: Int64 = -19

    public struct Opened: Sendable, Hashable {
        public let keyID: KeyID
        public let protected: Data
        public let payload: Data
        public let signature: Data
    }

    public static func protectedHeader(keyID: KeyID) -> Data {
        CBOR.encode([
            1: CBORValue.negative(algorithmEd25519),
            4: .bytes(keyID.bytes),
        ])
    }

    /// Bytes signed by Ed25519 for a COSE_Sign1 (the Sig_structure encoding).
    public static func toBeSigned(context: SignatureContext, protected: Data, payload: Data) -> Data {
        CBOR.encode([
            .text("Signature1"),
            .bytes(protected),
            .bytes(context.asciiData),
            .bytes(payload),
        ])
    }

    public static func sign(
        context: SignatureContext,
        payload: Data,
        signer: Signer
    ) throws -> (protected: Data, signature: Data, object: Data) {
        let keyID = KeyID.of(publicKey: signer.publicKey)
        let protected = protectedHeader(keyID: keyID)
        let signature = try signer.sign(toBeSigned(context: context, protected: protected, payload: payload))
        let object = CBOR.encode([
            .bytes(protected),
            .map([:]),
            .bytes(payload),
            .bytes(signature),
        ])
        return (protected, signature, object)
    }

    /// Open a COSE_Sign1 in RadioPost's form, or nil if malformed (RP-0 §5).
    public static func open(_ object: Data) -> Opened? {
        let outer: CBORValue
        do {
            outer = try CBOR.decode(object)
        } catch {
            return nil
        }
        guard case .array(let parts) = outer, parts.count == 4 else { return nil }
        guard case .bytes(let protected) = parts[0],
              case .map(let unprotected) = parts[1],
              unprotected.isEmpty,
              case .bytes(let payload) = parts[2],
              case .bytes(let signature) = parts[3],
              signature.count == Ed25519.signatureCount
        else {
            return nil
        }
        let header: CBORValue
        do {
            header = try CBOR.decode(protected)
        } catch {
            return nil
        }
        guard case .map(let map) = header else { return nil }
        guard map.keys.count == 2,
              let alg = map[1]?.integer, alg == Int(algorithmEd25519),
              case .bytes(let kidBytes) = map[4],
              let keyID = KeyID(bytes: kidBytes)
        else {
            return nil
        }
        return Opened(keyID: keyID, protected: protected, payload: payload, signature: signature)
    }

    public static func verify(
        context: SignatureContext,
        opened: Opened,
        publicKey: Data,
        verifier: SignatureVerifier = Ed25519.Verifier()
    ) -> Bool {
        verifier.verify(
            signature: opened.signature,
            over: toBeSigned(context: context, protected: opened.protected, payload: opened.payload),
            publicKey: publicKey
        )
    }
}
