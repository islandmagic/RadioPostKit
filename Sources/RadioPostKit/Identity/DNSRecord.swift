// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A `_radiopost` TXT record (RP-1 §7.1).
public enum RadiopostTXTRecord: Sendable, Hashable {
    case api(url: String)
    case key(kid: KeyID, publicKey: Data)

    /// Parse one TXT record. Returns `nil` when it must be ignored (RP-1 §7.1).
    public static func parse(_ txt: String) -> RadiopostTXTRecord? {
        var tags: [String: String] = [:]
        for raw in txt.split(separator: ";", omittingEmptySubsequences: false) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            guard let eq = part.firstIndex(of: "=") else { return nil }
            let name = part[..<eq].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if name.isEmpty || tags[String(name)] != nil { return nil }
            tags[String(name)] = String(value)
        }
        guard tags["v"] == "RP1" else { return nil }
        switch tags["t"] {
        case "api":
            guard let url = tags["url"], url.hasPrefix("https://"), !url.contains(where: \.isWhitespace) else {
                return nil
            }
            return .api(url: url)
        case "key":
            guard let kidHex = tags["kid"],
                  let kid = KeyID(hex: kidHex),
                  let p = tags["p"],
                  let publicKey = Data(base64Encoded: p),
                  publicKey.count == Ed25519.publicKeyCount,
                  KeyID.of(publicKey: publicKey) == kid
            else {
                return nil
            }
            return .key(kid: kid, publicKey: publicKey)
        default:
            return nil
        }
    }

    /// The API URL of a set of TXT records (RP-1 §7.1). The same `url` twice is one record; two
    /// different URLs leave the domain with no API.
    public static func api(of texts: [String]) -> String? {
        var urls: [String] = []
        for text in texts {
            if case .api(let url) = parse(text) {
                urls.append(url)
            }
        }
        guard let first = urls.first else { return nil }
        return urls.allSatisfy { $0 == first } ? first : nil
    }
}

/// How a gateway learned a post office (RP-1 §7.3).
public enum PostOfficeDiscovery: Sendable, Hashable {
    case dns
    case list(from: String)
}

/// Gateway trust in post offices (RP-1 §7.3).
public enum GatewayTrust {
    public static func trusts(
        domain: String,
        found: [String: PostOfficeDiscovery],
        blocked: Set<String>,
        only: Set<String>? = nil
    ) -> Bool {
        if blocked.contains(domain) { return false }
        if let only, !only.contains(domain) { return false }
        switch found[domain] {
        case .dns:
            return true
        case .list(let publisher):
            if blocked.contains(publisher) { return false }
            if case .dns = found[publisher] { return true }
            return false
        case nil:
            return false
        }
    }
}

/// What a post office makes of a domain it meets (RP-1 §7.5).
public enum OfficeMeeting: String, Sendable {
    case known
    case seen
    case ignored
}

public enum PostOfficeMeeting {
    public static func classify(
        domain: String,
        records: [String],
        own: Set<String>,
        accepted: Set<String>,
        blocked: Set<String>
    ) -> OfficeMeeting {
        if own.contains(domain) || blocked.contains(domain) {
            return .ignored
        }
        if accepted.contains(domain) {
            return .known
        }
        return RadiopostTXTRecord.api(of: records) != nil ? .seen : .ignored
    }
}
