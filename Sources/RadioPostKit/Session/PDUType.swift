// SPDX-License-Identifier: MIT OR Apache-2.0

/// RP-3 §4 and RP-7 §3.2: the PDU types, the value of key 0.
public enum PDUType: UInt64, Sendable, Hashable, CaseIterable {
    case hello = 1
    case welcome = 2
    case auth = 3
    case msg = 4
    case receipt = 5
    case request = 6
    case done = 7
    case error = 8
    case credential = 9
    case notice = 10
    /// RP-7 §3.2. Known to the framing; the session engines do not send or take it yet.
    case proof = 11
    /// RP-3 §5.11: an application for an account, from a caller with no credential.
    case apply = 12
    /// RP-3 §5.12: the answer to it.
    case applied = 13

    /// The name RP-3 §4 gives the type.
    public var name: String {
        switch self {
        case .hello: return "HELLO"
        case .welcome: return "WELCOME"
        case .auth: return "AUTH"
        case .msg: return "MSG"
        case .receipt: return "RECEIPT"
        case .request: return "REQUEST"
        case .done: return "DONE"
        case .error: return "ERROR"
        case .credential: return "CREDENTIAL"
        case .notice: return "NOTICE"
        case .proof: return "PROOF"
        case .apply: return "APPLY"
        case .applied: return "APPLIED"
        }
    }
}
