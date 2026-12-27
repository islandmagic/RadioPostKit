// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Why values do not fill a template (RP-2 §8.2). The raw value is the reason's text in `vectors/forms.json`.
public enum FormProblem: String, Error, Sendable, Hashable, CaseIterable {
    case unknownField = "a field the template does not have"
    case boundField = "a bound field among the values"
    case wrongType = "a value of the wrong type"
    case lineBreakInLine = "a line value with a line break"
    case overMax = "a value longer than the field's max"
    case emptyValue = "an empty value: an empty field is left out"
    case textEndsWithLineBreak = "a text value ending with a line break"
    case timePastEndOfDay = "a time past 23:59"
    case unknownChoice = "a choice the field does not have"
    case requiredMissing = "a required field missing"
}

/// A form's values checked against its template (RP-2 §8.2) and shown as text (RP-2 §8.4).
public enum FormValues {
    public static let lastMinuteOfDay: UInt64 = 1439
    private static let secondsPerDay: UInt64 = 86_400
    private static let secondsPerMinute: UInt64 = 60
    private static let minutesPerHour: UInt64 = 60
    private static let lineBreak = "\n"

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
        switch field.type {
        case .line, .text:
            return textProblem(field, value)
        case .date:
            return value.uint == nil ? .wrongType : nil
        case .time:
            guard let minutes = value.uint else { return .wrongType }
            return minutes > lastMinuteOfDay ? .timePastEndOfDay : nil
        case .choice:
            guard let index = value.uint else { return .wrongType }
            return index >= UInt64(field.choices?.count ?? 0) ? .unknownChoice : nil
        case .number:
            return integerText(value) == nil ? .wrongType : nil
        case .check:
            return value.boolValue == nil ? .wrongType : nil
        }
    }

    private static func textProblem(_ field: FormTemplate.Field, _ value: CBORValue) -> FormProblem? {
        guard let text = value.stringValue else { return .wrongType }
        if field.type == .line, text.contains(lineBreak) { return .lineBreakInLine }
        // `max` counts code points, not characters.
        if let max = field.max, text.unicodeScalars.count > max { return .overMax }
        if text.isEmpty { return .emptyValue }
        if field.type == .text, text.hasSuffix(lineBreak) { return .textEndsWithLineBreak }
        return nil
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
        var lines = [template.name, ""]
        for field in template.fields {
            guard let shown = shownValue(field, values: values, message: message) else { continue }
            if field.type == .text {
                lines.append("\(field.label):")
                lines.append(contentsOf: shown.components(separatedBy: lineBreak))
            } else {
                lines.append("\(field.label): \(shown)")
            }
        }
        return finish(lines, body: message.body)
    }

    /// The form's text without its template, or with values that do not fill it (RP-2 §8.4).
    public static func textWithoutTemplate(message: Message) -> String {
        guard let form = message.form else { return finish([], body: message.body) }
        var lines = ["Form \(form.template.lowercaseHex)", ""]
        for number in form.values.keys.sorted() {
            let value = form.values[number]!
            let shown = plainText(value)
            if case .text(let text) = value, text.contains(lineBreak) {
                lines.append("Field \(number):")
                lines.append(contentsOf: text.components(separatedBy: lineBreak))
            } else {
                lines.append("Field \(number): \(shown)")
            }
        }
        return finish(lines, body: message.body)
    }

    // MARK: - Formatting

    private static func shownValue(
        _ field: FormTemplate.Field,
        values: [UInt64: CBORValue],
        message: Message
    ) -> String? {
        if let bound = field.bound {
            switch bound {
            case .subject: return message.subject.isEmpty ? nil : message.subject
            case .date: return dateText(days: message.date / secondsPerDay)
            case .time: return timeText(minutes: minuteOfDay(seconds: message.date))
            }
        }
        guard let value = values[UInt64(field.n)] else { return nil }
        switch field.type {
        case .date:
            return value.uint.map(dateText(days:))
        case .time:
            return value.uint.map(timeText(minutes:))
        case .choice:
            return value.integer.flatMap { field.choices?[safe: $0] }
        case .check:
            return value.boolValue.map(yesNo)
        case .line, .text, .number:
            return plainText(value)
        }
    }

    /// A value as written with no template: text as it is, an integer in decimal, a bool `Yes` or `No`.
    private static func plainText(_ value: CBORValue) -> String {
        switch value {
        case .text(let text): return text
        case .bool(let flag): return yesNo(flag)
        default: return integerText(value) ?? ""
        }
    }

    private static func integerText(_ value: CBORValue) -> String? {
        switch value {
        case .unsigned(let n): return String(n)
        case .negative(let n): return String(n)
        default: return nil
        }
    }

    private static func yesNo(_ flag: Bool) -> String {
        flag ? "Yes" : "No"
    }

    /// The text ends with a line break; a non-empty `body` follows after an empty line.
    private static func finish(_ lines: [String], body: String) -> String {
        var out = lines.joined(separator: lineBreak) + lineBreak
        if !body.isEmpty {
            out += lineBreak + body
        }
        return out
    }

    private static func minuteOfDay(seconds: UInt64) -> UInt64 {
        (seconds % secondsPerDay) / secondsPerMinute
    }

    /// `HH:MM UTC` (RP-2 §8.4).
    private static func timeText(minutes: UInt64) -> String {
        String(format: "%02d:%02d UTC", Int(minutes / minutesPerHour), Int(minutes % minutesPerHour))
    }

    /// `YYYY-MM-DD` for days since 1970-01-01, UTC (RP-2 §8.4).
    private static func dateText(days: UInt64) -> String {
        let (year, month, day) = civilDate(daysSinceEpoch: Int64(clamping: days))
        return String(format: "%04lld-%02lld-%02lld", year, month, day)
    }

    /// Proleptic Gregorian date of a day count (Howard Hinnant's `civil_from_days`).
    private static func civilDate(daysSinceEpoch days: Int64) -> (year: Int64, month: Int64, day: Int64) {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
