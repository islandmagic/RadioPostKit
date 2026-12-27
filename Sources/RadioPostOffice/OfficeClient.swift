// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A client of one post office's API (RP-5 §1). It holds no state: logging in gives an
/// `OfficeSession`, and what needs no login is called here.
public struct OfficeClient: Sendable {
    public static let jsonType = "application/json"
    public static let joseType = "application/jose"

    /// The `url` of the domain's `t=api` record, used exactly as given in every signature
    /// (docs/SPEC_NOTES.md, RP-5 base URL spelling).
    public let baseURL: String
    let transport: any HTTPTransport

    public init(baseURL: String, transport: (any HTTPTransport)? = nil) {
        self.baseURL = baseURL
        self.transport = transport ?? URLSessionTransport(baseURL: baseURL)
    }

    /// Sends one request and returns the answer when its status is a success; any error answer
    /// becomes `OfficeError.problem` (RP-5 §1).
    func send(
        _ method: String,
        _ path: String,
        token: String? = nil,
        body: JSONValue? = nil,
        accept: String = OfficeClient.jsonType
    ) async throws -> HTTPResponse {
        var headers = ["Accept": accept]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        if body != nil { headers["Content-Type"] = Self.jsonType }
        let response: HTTPResponse
        do {
            response = try await transport.request(
                method: method, path: path, headers: headers, body: body?.serialized()
            )
        } catch let error as OfficeError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OfficeError.transport(error.localizedDescription)
        }
        if (200..<300).contains(response.status) { return response }
        if (400..<600).contains(response.status) { throw OfficeError.problem(Problem(response: response)) }
        throw OfficeError.unexpectedStatus(response.status)
    }

    /// A success whose body must be a JSON object.
    func sendForObject(
        _ method: String,
        _ path: String,
        token: String? = nil,
        body: JSONValue? = nil
    ) async throws -> JSONValue {
        let response = try await send(method, path, token: token, body: body)
        guard let value = JSONValue.parse(response.body), value.object != nil else {
            throw OfficeError.malformedResponse("\(path): not a JSON object")
        }
        return value
    }

    /// An address as one segment of a path, in lowercase (RP-0 §6.2). The `@` is written as it is;
    /// anything that would end the segment is escaped.
    static func pathSegment(address: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return Address.lowercased(address).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// A text member of an answer that must be there.
    static func required(_ key: String, in value: JSONValue, as path: String) throws -> String {
        guard let text = value[key]?.string else {
            throw OfficeError.malformedResponse("\(path): no \(key)")
        }
        return text
    }

    /// A credential member of an answer: base64url of the COSE object (RP-5 §6.1).
    static func credential(in value: JSONValue, as path: String) throws -> Credential {
        let text = try required("credential", in: value, as: path)
        guard let bytes = JWS.base64URLDecode(text), let credential = Credential(bytes: bytes) else {
            throw OfficeError.malformedResponse("\(path): credential does not decode")
        }
        return credential
    }
}
