// SPDX-License-Identifier: MIT OR Apache-2.0

/// Credential capability bits (RP-1 §4.1 key 9).
public struct CredentialFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public static let send = CredentialFlags(rawValue: 1)
    public static let receive = CredentialFlags(rawValue: 2)
    public static let role = CredentialFlags(rawValue: 4)
    public static let gateway = CredentialFlags(rawValue: 8)

    public static func named(_ names: [String]) -> CredentialFlags {
        var flags = CredentialFlags()
        for name in names {
            switch name {
            case "send": flags.insert(.send)
            case "receive": flags.insert(.receive)
            case "role": flags.insert(.role)
            case "gateway": flags.insert(.gateway)
            default: break
            }
        }
        return flags
    }
}
