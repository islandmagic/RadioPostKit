// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

extension OfficeClient {
    static func formPath(_ fingerprint: Data) -> String {
        "/forms/\(fingerprint.lowercaseHex)"
    }

    /// RP-5 §4.7: a form's template by its fingerprint, with no login. A client missing one asks its
    /// own post office, then that of the form's sender. The answer is not signed: only a template
    /// that hashes to `fingerprint` is returned.
    public func formTemplate(fingerprint: Data) async throws -> FormTemplate {
        guard fingerprint.count == FormTemplate.fingerprintByteCount else {
            throw OfficeError.invalidArgument("a template's fingerprint is 8 bytes")
        }
        let path = Self.formPath(fingerprint)
        let answer = try await sendForObject("GET", path)
        guard let bytes = JWS.base64URLDecode(try Self.required("template", in: answer, as: path)),
              let template = try? FormTemplate(encoding: bytes),
              template.fingerprint == fingerprint
        else {
            throw OfficeError.malformedResponse("\(path): not the template asked for")
        }
        return template
    }
}

extension OfficeSession {
    /// The largest template a post office takes, in bytes (RP-5 §6.8).
    public static let maxTemplateBytes = 65_536

    /// RP-5 §6.8: hands in a template that is not published, so that the post office can write its
    /// forms into email and serve it to others. The answer is the same when it held it already.
    public func publish(_ template: FormTemplate) async throws {
        let encoding = template.canonicalEncoding
        guard encoding.count <= Self.maxTemplateBytes else {
            throw OfficeError.invalidArgument("the template is over \(Self.maxTemplateBytes) bytes")
        }
        let path = OfficeClient.formPath(template.fingerprint)
        let answer = try await sendForObject("PUT", path, body: [
            "template": .string(JWS.base64URLEncode(encoding)),
        ])
        guard answer["fingerprint"]?.string == template.fingerprint.lowercaseHex else {
            throw OfficeError.malformedResponse("\(path): another fingerprint")
        }
    }
}
