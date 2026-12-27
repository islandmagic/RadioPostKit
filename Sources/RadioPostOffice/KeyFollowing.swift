// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

extension PostOfficeKey {
    /// The keys a client holds for its own post office after a contact with it (RP-1 §7.3).
    ///
    /// The keys in DNS, with those an info document signed by one of them adds (RP-1 §7.2), replace
    /// `held`: a new key is followed, and one no longer listed, a revoked one included, is dropped.
    /// With no keys in DNS, only an info document signed by a key held, or by the key that signed
    /// `credential`, changes them. When neither can be read, `held` comes back as it was.
    ///
    /// - Parameters:
    ///   - pinned: Keys the user added by hand. They are always kept, as given.
    ///   - dns: The keys in DNS by key ID in hex; empty when there are none or DNS was not reached.
    ///   - infoJWS: The info document as served; `nil` when it did not come. When `credential` is
    ///     given it must come from the URL the credential was issued at.
    ///   - credential: The client's current credential.
    public static func followed(
        held: [PostOfficeKey],
        pinned: [PostOfficeKey] = [],
        dns: [String: Data],
        infoJWS: String?,
        credential: Credential? = nil
    ) -> [PostOfficeKey] {
        var followed: [PostOfficeKey]
        if dns.isEmpty {
            let signers = Dictionary(
                (held + pinned).map { ($0.keyID.hex, $0.publicKey) },
                uniquingKeysWith: { first, _ in first }
            )
            let listed = infoJWS.flatMap { info in
                listedKeys(in: info, signedBy: signers)
                    ?? credential.flatMap { anchor(of: $0, in: info) }.flatMap { listedKeys(in: info, signedBy: $0) }
            }
            followed = listed ?? held
        } else {
            let listed = infoJWS.flatMap { listedKeys(in: $0, signedBy: dns) } ?? []
            let inDocument = Set(listed.map(\.publicKey))
            // The document gives a key its validity period, which DNS does not.
            followed = listed + dns.sorted { $0.key < $1.key }.map(\.value)
                .filter { !inDocument.contains($0) }
                .map(PostOfficeKey.knownOnlyFromDNS(publicKey:))
        }
        let byHand = Set(pinned.map(\.publicKey))
        followed.removeAll { byHand.contains($0.publicKey) }
        return pinned + followed
    }

    /// The keys an info document lists, when one of `signers` signed it; `nil` when none did, or it
    /// lists none.
    private static func listedKeys(in infoJWS: String, signedBy signers: [String: Data]) -> [PostOfficeKey]? {
        guard let document = try? SignedDocument.payload(of: infoJWS, keys: signers) else { return nil }
        let keys = keys(listedIn: document)
        return keys.isEmpty ? nil : keys
    }

    /// The key that signed `credential`, from those the document lists, by key ID in hex. The
    /// document is read unchecked here, only to find it: a key someone else put there did not sign
    /// the credential.
    private static func anchor(of credential: Credential, in infoJWS: String) -> [String: Data]? {
        let parts = infoJWS.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let payload = JWS.base64URLDecode(String(parts[1])),
              let document = JSONValue.parse(payload)
        else {
            return nil
        }
        let signer = keys(listedIn: document).first {
            $0.keyID == credential.opened.keyID
                && COSESign1.verify(context: .credential, opened: credential.opened, publicKey: $0.publicKey)
        }
        return signer.map { [$0.keyID.hex: $0.publicKey] }
    }

    private static func keys(listedIn document: JSONValue) -> [PostOfficeKey] {
        (document["keys"]?.array ?? []).compactMap(PublishedKey.init).map {
            $0.postOfficeKey ?? .knownOnlyFromDNS(publicKey: $0.publicKey)
        }
    }
}
