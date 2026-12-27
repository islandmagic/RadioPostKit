// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import Testing

@Suite("RP-5 §1 problem details")
struct ProblemTests {
    private func problem(_ status: Int, _ body: String, headers: [String: String] = [:]) -> Problem {
        Problem(response: HTTPResponse(status: status, headers: headers, body: Data(body.utf8)))
    }

    @Test("code and name give the RP-0 §9.3 error")
    func codeAndName() {
        let found = problem(422, #"{"type": "about:blank", "title": "Credential expired", "status": 422, "code": 4, "name": "credential-expired"}"#)
        #expect(found.error == .credentialExpired)
        #expect(found.name == "credential-expired")
        #expect(found.status == 422)
        #expect(found.title == "Credential expired")
    }

    @Test("every error maps from its number and from its name")
    func everyError() {
        for error in ErrorCode.allCases {
            #expect(problem(422, #"{"code": \#(error.rawValue)}"#).error == error)
            #expect(problem(422, #"{"name": "\#(error.name)"}"#).error == error)
        }
    }

    @Test("an unknown code with a known name falls back to the name; an unknown name keeps the text")
    func unknownMembers() {
        #expect(problem(422, #"{"code": 99, "name": "time-skew"}"#).error == .timeSkew)
        let unknown = problem(422, #"{"code": 99, "name": "something-new"}"#)
        #expect(unknown.error == nil)
        #expect(unknown.name == "something-new")
    }

    @Test("without a body the status says the error when it can")
    func statusAlone() {
        let table: [(Int, ErrorCode?)] = [
            (400, .malformed), (401, .notAuthorized), (403, nil), (404, .unknownMessage),
            (409, .alreadyHave), (413, .tooLarge), (422, nil), (429, .busy), (500, .internal),
            (502, .postOfficeUnreachable), (504, .timeout), (507, .quotaExceeded),
        ]
        for (status, expected) in table {
            #expect(problem(status, "<html>").error == expected, Comment(rawValue: "\(status)"))
        }
    }

    @Test("operates and Retry-After are kept")
    func extraMembers() {
        let refused = problem(403, #"{"code": 13, "name": "refused-by-policy", "operates": "KK4ODA"}"#)
        #expect(refused.error == .refusedByPolicy)
        #expect(refused.operates == "KK4ODA")
        let busy = problem(429, #"{"code": 17, "name": "busy"}"#, headers: ["retry-after": "30"])
        #expect(busy.retryAfter == 30)
    }

    @Test("an error answer becomes a thrown problem; a login failure says to log in again")
    func thrown() async {
        struct Answering: HTTPTransport {
            func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
                HTTPResponse(status: 401, body: Data(#"{"code": 10, "name": "not-authorized"}"#.utf8))
            }
        }
        let client = OfficeClient(baseURL: radiopostAPI, transport: Answering())
        do {
            _ = try await client.applicationStatus(id: "ap_x")
            Issue.record("expected a problem")
        } catch let error as OfficeError {
            #expect(error.errorCode == .notAuthorized)
            #expect(error.needsLogin)
        } catch {
            Issue.record("\(error)")
        }
    }

    @Test("a status that is no answer of the API is its own error")
    func unexpectedStatus() async {
        struct Redirecting: HTTPTransport {
            func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
                HTTPResponse(status: 302)
            }
        }
        let client = OfficeClient(baseURL: radiopostAPI, transport: Redirecting())
        await #expect(throws: OfficeError.unexpectedStatus(302)) {
            _ = try await client.challenge()
        }
    }

    @Test("the default transport refuses a base URL that is not HTTPS (RP-5 §1)")
    func httpsOnly() async {
        let client = OfficeClient(baseURL: "http://po.example/rp/v1")
        await #expect(throws: OfficeError.insecureBaseURL) {
            _ = try await client.challenge()
        }
    }
}
