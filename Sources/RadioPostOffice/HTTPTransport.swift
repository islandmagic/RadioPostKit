// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// An answer from the post office: status, headers and body (RP-5 §1).
public struct HTTPResponse: Sendable, Hashable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// A header's value; names compare without regard to case.
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Carries one HTTPS request to a post office API. Tests inject a replay transport.
///
/// `path` is relative to the base URL (RP-5 §1) and starts with `/`; it holds the query when
/// there is one. The transport fails only when no answer came: any status is an answer.
public protocol HTTPTransport: Sendable {
    func request(
        method: String,
        path: String,
        headers: [String: String],
        body: Data?
    ) async throws -> HTTPResponse
}

/// The default transport: HTTPS through `URLSession` (RP-5 §1: HTTPS only, TLS 1.2 or later).
public struct URLSessionTransport: HTTPTransport {
    public static let secureScheme = "https://"

    public let baseURL: String
    private let session: URLSession

    /// `baseURL` is used exactly as given (docs/SPEC_NOTES.md, RP-5 base URL spelling).
    public init(baseURL: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func request(
        method: String,
        path: String,
        headers: [String: String],
        body: Data?
    ) async throws -> HTTPResponse {
        guard baseURL.lowercased().hasPrefix(Self.secureScheme),
              let url = URL(string: baseURL + path)
        else {
            throw OfficeError.insecureBaseURL
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.httpBody = body
        for (name, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            try Task.checkCancellation()
            throw OfficeError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw OfficeError.transport("not an HTTP answer")
        }
        var answered: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String {
                answered[name.lowercased()] = value
            }
        }
        return HTTPResponse(status: http.statusCode, headers: answered, body: data)
    }
}
