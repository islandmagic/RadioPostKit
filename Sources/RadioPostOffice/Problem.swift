// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A problem details answer (RFC 9457) with RP-5 §1's extra members `code` and `name`.
public struct Problem: Sendable, Hashable {
    public var status: Int
    public var type: String
    /// For people; never compared (vectors/README).
    public var title: String?
    public var detail: String?
    /// The RP-0 §9.3 error, from `code`, else `name`, else the status when it names one (RP-5 §1).
    public var error: ErrorCode?
    /// `name` as the post office wrote it, which may be one this kit does not know.
    public var name: String?
    /// `operates`, the callsign of an operator, on a refusal that protects one (RP-5 §7.1).
    public var operates: String?
    /// `Retry-After` of a `429`, in seconds (RP-5 §1).
    public var retryAfter: TimeInterval?

    public static let aboutBlank = "about:blank"
    public static let retryAfterHeader = "Retry-After"

    public init(
        status: Int,
        type: String = Problem.aboutBlank,
        title: String? = nil,
        detail: String? = nil,
        error: ErrorCode? = nil,
        name: String? = nil,
        operates: String? = nil,
        retryAfter: TimeInterval? = nil
    ) {
        self.status = status
        self.type = type
        self.title = title
        self.detail = detail
        self.error = error
        self.name = name
        self.operates = operates
        self.retryAfter = retryAfter
    }

    /// Reads an error answer. A body that is not problem details still gives a problem, with the
    /// status and whatever error that status alone says (RP-5 §1's table).
    public init(response: HTTPResponse) {
        let body = JSONValue.parse(response.body)
        let name = body?["name"]?.string
        let numbered = body?["code"]?.uint.flatMap { ErrorCode(rawValue: $0) }
        let named = name.flatMap { ErrorCode(name: $0) }
        self.init(
            status: response.status,
            type: body?["type"]?.string ?? Self.aboutBlank,
            title: body?["title"]?.string,
            detail: body?["detail"]?.string,
            error: numbered ?? named ?? Self.error(forStatus: response.status),
            name: name,
            operates: body?["operates"]?.string,
            retryAfter: response.header(Self.retryAfterHeader).flatMap { TimeInterval($0) }
        )
    }

    /// The one error a status says by itself (RP-5 §1); 403 and 422 alone name none.
    public static func error(forStatus status: Int) -> ErrorCode? {
        switch status {
        case 400: .malformed
        case 401: .notAuthorized
        case 404: .unknownMessage
        case 409: .alreadyHave
        case 413: .tooLarge
        case 429: .busy
        case 500: .internal
        case 502: .postOfficeUnreachable
        case 504: .timeout
        case 507: .quotaExceeded
        default: nil
        }
    }
}

/// What went wrong talking to a post office.
public enum OfficeError: Error, Sendable, Hashable {
    /// The post office answered with a problem (RP-5 §1).
    case problem(Problem)
    /// A status that is neither a success nor an error the API defines.
    case unexpectedStatus(Int)
    /// A success whose body is not what the endpoint promises.
    case malformedResponse(String)
    /// No answer came.
    case transport(String)
    /// A signed document or credential that did not verify (RP-0 §5, RP-1 §7.2): `malformed` or
    /// `signature-invalid`.
    case document(ErrorCode)
    /// The caller gave something the request cannot be made of.
    case invalidArgument(String)
    /// The base URL is not an HTTPS URL (RP-5 §1).
    case insecureBaseURL

    /// The RP-0 §9.3 error behind this failure, when it has one.
    public var errorCode: ErrorCode? {
        switch self {
        case .problem(let problem): problem.error
        case .document(let code): code
        default: nil
        }
    }

    /// The token was missing, unknown or expired: log in again (RP-5 §1, §2).
    public var needsLogin: Bool {
        if case .problem(let problem) = self { return problem.status == 401 }
        return false
    }
}
