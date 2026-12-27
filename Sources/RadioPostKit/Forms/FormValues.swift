// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Why values do not fill a template (RP-2 §8.2). The raw value is the reason's text in `vectors/forms.json`.
public enum FormProblem: String, Error, Sendable, Hashable, CaseIterable {
    case unknownField = "a field the template does not have"
    case boundField = "a bound field among the values"
    case headingField = "a heading among the values"
    case wrongType = "a value of the wrong type"
    case lineBreakInLine = "a line value with a line break"
    case overMax = "a value longer than the field's max"
    case emptyValue = "an empty value: an empty field is left out"
    case textEndsWithLineBreak = "a text value ending with a line break"
    case timePastEndOfDay = "a time past 23:59"
    case unknownChoice = "a choice the field does not have"
    case positionOutOfRange = "a position out of range"
    case tooManyRows = "more rows than the field's max"
    case emptyRow = "an empty row"
    case unknownColumn = "a column the field does not have"
    case requiredColumnMissing = "a required column missing"
    case requiredMissing = "a required field missing"
}

/// A form's values checked against its template (RP-2 §8.2) and shown as text (RP-2 §8.4).
public enum FormValues {
    public static let lastMinuteOfDay: UInt64 = 1439

    // MARK: - Fill check (RP-2 §8.2)

    /// Why these values do not fill the template, or `nil` when they do.
    ///
    /// Checks the values in field-number order, then the required fields, so the first
    /// problem found is the same everywhere.
    public static func problem(template: FormTemplate, values: [UInt64: CBORValue]) -> FormProblem? {
        for number in values.keys.sorted() {
            if let problem = problem(template: template, number: number, value: values[number]!) {
                return problem
            }
        }
        let missing = template.fields.contains { $0.required && $0.bound == nil && values[UInt64($0.n)] == nil }
        return missing ? .requiredMissing : nil
    }

    /// True when the values fill the template.
    public static func fills(template: FormTemplate, values: [UInt64: CBORValue]) -> Bool {
        problem(template: template, values: values) == nil
    }

    private static func problem(template: FormTemplate, number: UInt64, value: CBORValue) -> FormProblem? {
        guard let field = template.field(numbered: number) else { return .unknownField }
        guard field.bound == nil else { return .boundField }
        return problem(field, value)
    }

    /// Why `value` is not one of `field`, or of a column of a `rows` field.
    private static func problem(_ field: FormTemplate.Field, _ value: CBORValue) -> FormProblem? {
        switch field.type {
        case .line, .text:
            return textProblem(field, value)
        case .date, .datetime:
            return value.uint == nil ? .wrongType : nil
        case .time:
            guard let minutes = value.uint else { return .wrongType }
            return minutes > lastMinuteOfDay ? .timePastEndOfDay : nil
        case .choice:
            guard let index = value.uint else { return .wrongType }
            return index >= UInt64(field.choices?.count ?? 0) ? .unknownChoice : nil
        case .multi:
            guard let bits = value.uint else { return .wrongType }
            if bits == 0 { return .emptyValue }
            // A shift by 64, for a field with every choice there can be, leaves nothing.
            return bits >> UInt64(field.choices?.count ?? 0) == 0 ? nil : .unknownChoice
        case .number:
            switch value {
            case .unsigned, .negative: return nil
            default: return .wrongType
            }
        case .check:
            return value.boolValue == nil ? .wrongType : nil
        case .position:
            do throws(FormProblem) {
                _ = try FormPosition(cbor: value)
                return nil
            } catch {
                return error
            }
        case .rows:
            return rowsProblem(field, value)
        case .heading:
            return .headingField
        }
    }

    private static func textProblem(_ field: FormTemplate.Field, _ value: CBORValue) -> FormProblem? {
        // By code point: a CR LF is one character in Swift, with no LF to find in it.
        guard let text = value.stringValue?.unicodeScalars else { return .wrongType }
        if field.type == .line, text.contains("\n") { return .lineBreakInLine }
        // `max` counts code points, not characters.
        if let max = field.max, text.count > max { return .overMax }
        if text.isEmpty { return .emptyValue }
        if field.type == .text, text.last == "\n" { return .textEndsWithLineBreak }
        return nil
    }

    private static func rowsProblem(_ field: FormTemplate.Field, _ value: CBORValue) -> FormProblem? {
        guard let rows = value.arrayValue else { return .wrongType }
        if rows.isEmpty { return .emptyValue }
        if let max = field.max, rows.count > max { return .tooManyRows }
        for row in rows {
            if let problem = rowProblem(columns: field.columns ?? [], row) { return problem }
        }
        return nil
    }

    private static func rowProblem(columns: [FormTemplate.Field], _ row: CBORValue) -> FormProblem? {
        guard let cells = row.mapValue else { return .wrongType }
        if cells.isEmpty { return .emptyRow }
        let numbers = cells.keys.compactMap(\.uint).sorted()
        for number in numbers {
            guard let column = columns.first(where: { UInt64($0.n) == number }) else { return .unknownColumn }
            if let problem = problem(column, cells[.unsigned(number)]!) { return problem }
        }
        // Keys that are no number sort after those that are (RP-0 §4.1).
        if numbers.count < cells.count { return .unknownColumn }
        let missing = columns.contains { $0.required && cells[.unsigned(UInt64($0.n))] == nil }
        return missing ? .requiredColumnMissing : nil
    }

    // MARK: - Text shown (RP-2 §8.4)

    /// The text a form message shows as: with its template when the template is the form's and the
    /// values fill it, otherwise without. `nil` when the message holds no form.
    public static func shownText(message: Message, template: FormTemplate?) -> String? {
        guard let form = message.form else { return nil }
        if let template, template.fingerprint == form.template, fills(template: template, values: form.values) {
            return text(template: template, message: message)
        }
        return textWithoutTemplate(message: message)
    }

    /// The form's text with its template (RP-2 §8.4). The caller has checked the values fill it.
    /// A message with no form shows as its template's name and bound fields only.
    public static func text(template: FormTemplate, message: Message) -> String {
        let values = message.form?.values ?? [:]
        let title = [template.name, ""]
        var lines = title
        // Shown only once a field of its section is.
        var heading: String?
        for field in template.fields {
            if field.type == .heading {
                heading = field.label
                continue
            }
            guard let shown = shownValue(field, values: values, message: message) else { continue }
            if let label = heading {
                if lines.count > title.count { lines.append("") }
                lines.append(label)
                heading = nil
            }
            let standsAlone = field.type == .text || field.type == .rows
            lines.append(contentsOf: labelled(field.label, shown, onLinesAfter: standsAlone))
        }
        return finish(lines, body: message.body)
    }

    /// The form's text without its template, or with values that do not fill it (RP-2 §8.4).
    public static func textWithoutTemplate(message: Message) -> String {
        guard let form = message.form else { return finish([], body: message.body) }
        var lines = ["Form \(form.template.lowercaseHex)", ""]
        for number in form.values.keys.sorted() {
            let shown = FormText.plain(form.values[number]!)
            let hasLineBreak = shown.unicodeScalars.contains("\n")
            lines.append(contentsOf: labelled("Field \(number)", shown, onLinesAfter: hasLineBreak))
        }
        return finish(lines, body: message.body)
    }

    // MARK: - Formatting

    private static func shownValue(
        _ field: FormTemplate.Field,
        values: [UInt64: CBORValue],
        message: Message
    ) -> String? {
        switch field.bound {
        case .subject: return message.subject.isEmpty ? nil : message.subject
        case .date: return FormText.date(seconds: message.date)
        case .time: return FormText.time(seconds: message.date)
        case nil: return values[UInt64(field.n)].map { FormText.value($0, of: field) }
        }
    }

    private static func labelled(_ label: String, _ shown: String, onLinesAfter: Bool) -> [String] {
        onLinesAfter ? ["\(label):"] + FormText.lines(of: shown) : ["\(label): \(shown)"]
    }

    /// The text ends with a line break; a non-empty `body` follows after an empty line.
    private static func finish(_ lines: [String], body: String) -> String {
        var out = lines.joined(separator: FormText.lineBreak) + FormText.lineBreak
        if !body.isEmpty {
            out += FormText.lineBreak + body
        }
        return out
    }
}
