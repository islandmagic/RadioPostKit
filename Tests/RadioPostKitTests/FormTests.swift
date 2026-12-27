// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-2 §8 forms")
struct FormTests {
    private static func template(file: String) throws -> FormTemplate {
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        return try FormTemplate(json: VectorLoader.form(named: name))
    }

    private static func root() throws -> [String: Any] {
        try VectorLoader.json(named: "forms") as! [String: Any]
    }

    private static let ics213 = try! template(file: "forms/ics-213.json")

    @Test("each template encodes to canonical_hex and has its fingerprint (RP-2 §8.1)")
    func templates() throws {
        for item in try Self.root()["templates"] as! [[String: Any]] {
            let file = item["file"] as! String
            let template = try Self.template(file: file)
            #expect(template.canonicalEncoding.lowercaseHex == item["canonical_hex"] as! String, Comment(rawValue: file))
            #expect(template.fingerprint.lowercaseHex == item["fingerprint_hex"] as! String, Comment(rawValue: file))
        }
    }

    @Test("a form message shows with and without its template (RP-2 §8.4)")
    func shown() throws {
        for item in try Self.root()["shown"] as! [[String: Any]] {
            let name = item["message"] as! String
            let template = try Self.template(file: item["template_file"] as! String)
            let message = try MessageVectorSupport.message(MessageVectorSupport.entry(named: name))
            let form = try #require(message.form)
            #expect(form.template == template.fingerprint, Comment(rawValue: name))

            #expect(FormValues.text(template: template, message: message) == item["text"] as! String)
            #expect(FormValues.textWithoutTemplate(message: message) == item["text_without_template"] as! String)

            #expect(FormValues.shownText(message: message, template: template) == (item["text"] as! String))
            #expect(FormValues.shownText(message: message, template: nil) == (item["text_without_template"] as! String))
        }
    }

    @Test("values are checked against the template (RP-2 §8.2)")
    func checks() throws {
        let checks = try Self.root()["checks"] as! [[String: Any]]
        #expect(checks.count == 10)
        for item in checks {
            let what = item["what"] as! String
            let values = Dictionary(
                uniqueKeysWithValues: (item["values"] as! [String: Any]).map {
                    (UInt64($0.key)!, MessageVectorSupport.plain($0.value))
                }
            )
            let expected = item["expect"] as! String
            let problem = FormValues.problem(template: Self.ics213, values: values)
            #expect(problem?.rawValue ?? "fills the template" == expected, Comment(rawValue: what))
        }
    }

    @Test("a template with a different value shows without it (RP-2 §8.4)")
    func valuesThatDoNotFill() throws {
        var message = try MessageVectorSupport.message(MessageVectorSupport.entry(named: "shelter3-213"))
        message.form?.values[2] = .unsigned(5)
        #expect(
            FormValues.shownText(message: message, template: Self.ics213)
                == FormValues.textWithoutTemplate(message: message)
        )
    }

    @Test("a message with no form has no form text")
    func noForm() throws {
        let message = try MessageVectorSupport.message(MessageVectorSupport.entry(named: "maria-419"))
        #expect(FormValues.shownText(message: message, template: Self.ics213) == nil)
    }

    @Test("typed values: choice, check, number, date and time (RP-2 §8.1, §8.4)")
    func typedValues() throws {
        let template = try FormTemplate(name: "Status", fields: [
            .init(n: 1, label: "Level", type: .choice, choices: ["Low", "High"]),
            .init(n: 2, label: "Safe", type: .check),
            .init(n: 3, label: "Count", type: .number),
            .init(n: 4, label: "Day", type: .date),
            .init(n: 5, label: "At", type: .time),
        ])
        let values: [UInt64: CBORValue] = [
            1: .unsigned(1), 2: .bool(true), 3: .negative(-4), 4: .unsigned(20_400), 5: .unsigned(65),
        ]
        #expect(FormValues.problem(template: template, values: values) == nil)
        let message = Message(
            from: "a@example.com", to: ["b@example.com"], date: 0, subject: "", body: "ok\n",
            form: .init(template: template.fingerprint, values: values)
        )
        #expect(FormValues.text(template: template, message: message)
            == "Status\n\nLevel: High\nSafe: Yes\nCount: -4\nDay: 2025-11-08\nAt: 01:05 UTC\n\nok\n")
        #expect(FormValues.problem(template: template, values: [1: .unsigned(2)]) == .unknownChoice)
        #expect(FormValues.problem(template: template, values: [5: .unsigned(1440)]) == .timePastEndOfDay)
        #expect(FormValues.problem(template: template, values: [2: .unsigned(1)]) == .wrongType)
    }

    @Test("a template with a repeated field number is refused (RP-2 §8.1)")
    func refusesRepeatedNumber() {
        #expect(throws: FormTemplateError.self) {
            try FormTemplate(name: "x", fields: [.init(n: 1, label: "a", type: .line), .init(n: 1, label: "b", type: .line)])
        }
    }
}
