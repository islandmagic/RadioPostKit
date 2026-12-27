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

    // MARK: - Every type

    private static func everyType() throws -> [String: Any] {
        try root()["every_type"] as! [String: Any]
    }

    private static func template(json: Any) throws -> FormTemplate {
        try FormTemplate(json: JSONSerialization.data(withJSONObject: json))
    }

    @Test("the template of every type encodes, reads back and prints (RP-2 §8.1)")
    func everyTypeTemplate() throws {
        let vector = try Self.everyType()
        let template = try Self.template(json: vector["template"]!)
        #expect(template.canonicalEncoding.lowercaseHex == vector["canonical_hex"] as! String)
        #expect(template.fingerprint.lowercaseHex == vector["fingerprint_hex"] as! String)
        #expect(template.cbor.diagnosticNotation == vector["diagnostic"] as! String)
    }

    @Test("a template reads back from its CBOR and its JSON (RP-2 §8.1, §8.3)")
    func templatesReadBack() throws {
        var templates = try (Self.root()["templates"] as! [[String: Any]]).map {
            try Self.template(file: $0["file"] as! String)
        }
        #expect(templates.count == 18)
        templates.append(try Self.template(json: Self.everyType()["template"]!))
        for template in templates {
            #expect(try FormTemplate(encoding: template.canonicalEncoding) == template)
            #expect(try FormTemplate(json: JSONEncoder().encode(template)) == template)
        }
    }

    @Test("a template keeps RP-2 §8.1's rules, or is not one")
    func templateRules() throws {
        let cases = try Self.everyType()["templates"] as! [[String: Any]]
        #expect(cases.count == 21)
        for item in cases {
            var verdict = "keeps the rules"
            do {
                _ = try Self.template(json: item["template"]!)
            } catch let error as FormTemplateError {
                verdict = error.reason
            }
            #expect(verdict == item["expect"] as! String, Comment(rawValue: item["what"] as! String))
        }
    }

    @Test("messages of every type show with and without the template (RP-2 §8.4)")
    func everyTypeMessages() throws {
        let vector = try Self.everyType()
        let template = try Self.template(json: vector["template"]!)
        let messages = vector["messages"] as! [[String: Any]]
        #expect(messages.count == 2)
        for item in messages {
            let what = Comment(rawValue: item["what"] as! String)
            let bytes = try #require(Data(hexString: item["canonical_hex"] as! String))
            let message = try Message(cbor: CBOR.decode(bytes))
            #expect(CBOR.encode(message.cbor) == bytes, what)
            #expect(FormValues.shownText(message: message, template: template) == item["text"] as? String, what)
            #expect(
                FormValues.shownText(message: message, template: nil) == item["text_without_template"] as? String,
                what
            )
        }
    }

    @Test("a value of each type is written as RP-2 §8.4 says")
    func valuesShown() throws {
        let vector = try Self.everyType()
        let template = try Self.template(json: vector["template"]!)
        let cases = vector["values_shown"] as! [[String: Any]]
        #expect(cases.count == 28)
        for item in cases {
            let field = try #require(template.field(numbered: UInt64(item["field"] as! Int)))
            // The field alone, so that the text is its lines and no others.
            let alone = try FormTemplate(name: "T", fields: [field])
            let message = Message(
                from: "a@example.com", to: ["b@example.com"], date: 0, subject: "", body: "",
                form: .init(
                    template: alone.fingerprint,
                    values: [UInt64(field.n): MessageVectorSupport.plain(item["value"]!)]
                )
            )
            let separator = field.type == .rows ? "\n" : " "
            #expect(
                FormValues.shownText(message: message, template: alone)
                    == "T\n\n\(field.label):\(separator)\(item["shown"] as! String)\n",
                Comment(rawValue: item["what"] as! String)
            )
        }
    }

    @Test("values of every type are checked against the template (RP-2 §8.2)")
    func everyTypeChecks() throws {
        let vector = try Self.everyType()
        let template = try Self.template(json: vector["template"]!)
        let checks = vector["checks"] as! [[String: Any]]
        #expect(checks.count == 28)
        for item in checks {
            let values = Dictionary(
                uniqueKeysWithValues: (item["values"] as! [String: Any]).map {
                    (UInt64($0.key)!, MessageVectorSupport.plain($0.value))
                }
            )
            let problem = FormValues.problem(template: template, values: values)
            #expect(
                problem?.rawValue ?? "fills the template" == item["expect"] as! String,
                Comment(rawValue: item["what"] as! String)
            )
        }
    }

    @Test("CBOR that is not exactly a template's encoding is refused (RP-5 §6.8)", arguments: [
        ("an unknown key", [1: "T", 2: [], 4: 1]),
        ("no fields", [1: "T"]),
        ("a note that is not text", [1: "T", 2: [], 3: 1]),
        ("an unknown field key", [1: "T", 2: [[1: 1, 2: "A", 3: 0, 11: 1]]]),
        ("an unknown type", [1: "T", 2: [[1: 1, 2: "A", 3: 12]]]),
        ("required written as false", [1: "T", 2: [[1: 1, 2: "A", 3: 0, 4: false]]]),
        ("a max written as text", [1: "T", 2: [[1: 1, 2: "A", 3: 0, 7: "9"]]]),
        ("a choice that is not text", [1: "T", 2: [[1: 1, 2: "A", 3: 5, 5: ["x", 1]]]]),
        ("an unknown bound", [1: "T", 2: [[1: 1, 2: "A", 3: 0, 6: 4]]]),
        ("a negative number", [1: "T", 2: [[1: -1, 2: "A", 3: 0]]]),
        ("a list", [1, 2]),
    ] as [(String, CBORValue)])
    func refusesOtherEncodings(what: String, value: CBORValue) {
        #expect(throws: FormTemplateError.self, Comment(rawValue: what)) {
            try FormTemplate(encoding: CBOR.encode(value))
        }
    }

    @Test("a multi field may use all 64 bits, and extreme integers show (RP-2 §8.1, §8.4)")
    func extremes() throws {
        let template = try FormTemplate(name: "T", fields: [
            .init(n: 1, label: "All", type: .multi, choices: (0..<64).map(String.init)),
            .init(n: 2, label: "Least", type: .number, scale: 9),
            .init(n: 3, label: "Day", type: .date),
            .init(n: 4, label: "At", type: .position),
        ])
        let values: [UInt64: CBORValue] = [
            1: .unsigned(1 << 63), 2: .negative(.min), 3: .unsigned(.max), 4: [0, 0, .unsigned(.max)],
        ]
        #expect(FormValues.problem(template: template, values: values) == nil)
        let message = Message(
            from: "a@example.com", to: ["b@example.com"], date: 0, subject: "", body: "",
            form: .init(template: template.fingerprint, values: values)
        )
        let text = FormValues.text(template: template, message: message)
        #expect(text.contains("All: 63\n"))
        #expect(text.contains("Least: -9223372036.854775808\n"))
        #expect(text.contains("±18446744073709551.6 km\n"))
    }

    @Test("a CR LF in a line value is a line break (RP-2 §8.2)")
    func carriageReturn() throws {
        let template = try FormTemplate(name: "T", fields: [
            .init(n: 1, label: "A", type: .line), .init(n: 2, label: "B", type: .text),
        ])
        #expect(FormValues.problem(template: template, values: [1: "a\r\nb"]) == .lineBreakInLine)
        #expect(FormValues.problem(template: template, values: [2: "a\r\n"]) == .textEndsWithLineBreak)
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
