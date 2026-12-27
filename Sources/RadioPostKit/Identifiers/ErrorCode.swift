// SPDX-License-Identifier: MIT OR Apache-2.0

/// Shared error codes for RP-3 and RP-5 (RP-0 §9.3).
public enum ErrorCode: UInt64, Sendable, Hashable, CaseIterable {
    case unsupportedVersion = 1
    case malformed = 2
    case credentialInvalid = 3
    case credentialExpired = 4
    case credentialRevoked = 5
    case credentialRequired = 6
    case unknownPostOffice = 7
    case signatureInvalid = 8
    case timeSkew = 9
    case notAuthorized = 10
    case tooLarge = 11
    case quotaExceeded = 12
    case refusedByPolicy = 13
    case alreadyHave = 14
    case unknownMessage = 15
    case postOfficeUnreachable = 16
    case busy = 17
    case timeout = 18
    case `internal` = 19

    /// The wire / problem-details name (RP-0 §9.3).
    public var name: String {
        switch self {
        case .unsupportedVersion: return "unsupported-version"
        case .malformed: return "malformed"
        case .credentialInvalid: return "credential-invalid"
        case .credentialExpired: return "credential-expired"
        case .credentialRevoked: return "credential-revoked"
        case .credentialRequired: return "credential-required"
        case .unknownPostOffice: return "unknown-post-office"
        case .signatureInvalid: return "signature-invalid"
        case .timeSkew: return "time-skew"
        case .notAuthorized: return "not-authorized"
        case .tooLarge: return "too-large"
        case .quotaExceeded: return "quota-exceeded"
        case .refusedByPolicy: return "refused-by-policy"
        case .alreadyHave: return "already-have"
        case .unknownMessage: return "unknown-message"
        case .postOfficeUnreachable: return "post-office-unreachable"
        case .busy: return "busy"
        case .timeout: return "timeout"
        case .internal: return "internal"
        }
    }

    public init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = match
    }
}
