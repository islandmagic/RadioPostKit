// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// How RP-2 §8.4 writes values as text.
enum FormText {
    static let lineBreak = "\n"
    static let cellSeparator = " | "
    private static let choiceSeparator = ", "
    private static let secondsPerDay: UInt64 = 86_400
    private static let secondsPerMinute: UInt64 = 60
    private static let minutesPerHour: UInt64 = 60
    private static let minutesPerDay: UInt64 = 1_440
    /// Days from 0000-03-01 to 1970-01-01.
    private static let daysToEpoch: Int64 = 719_468

    /// A value of `field` (or of a column). The caller has checked that it is one.
    static func value(_ value: CBORValue, of field: FormTemplate.Field) -> String {
        switch field.type {
        case .date:
            return value.uint.map(date(days:)) ?? plain(value)
        case .time:
            return value.uint.map(time(minutes:)) ?? plain(value)
        case .datetime:
            return value.uint.map { "\(date(days: $0 / minutesPerDay)) \(time(minutes: $0 % minutesPerDay))" }
                ?? plain(value)
        case .choice:
            return value.integer.flatMap { field.choices?[safe: $0] } ?? plain(value)
        case .multi:
            guard let bits = value.uint else { return plain(value) }
            return (field.choices ?? []).enumerated()
                .filter { bits >> UInt64($0.offset) & 1 == 1 }
                .map(\.element)
                .joined(separator: choiceSeparator)
        case .number:
            return number(value, of: field)
        case .position:
            return (try? FormPosition(cbor: value))?.text ?? plain(value)
        case .rows:
            return table(value, columns: field.columns ?? [])
        case .line, .text, .check, .heading:
            return plain(value)
        }
    }

    /// A value as written with no template: text as it is, an integer in decimal, a bool `Yes` or
    /// `No`, and any other in CBOR diagnostic notation.
    static func plain(_ value: CBORValue) -> String {
        switch value {
        case .text(let text): return text
        case .bool(let flag): return flag ? "Yes" : "No"
        default: return value.diagnosticNotation
        }
    }

    /// The lines of a text, split at every LF, also one that follows a CR.
    static func lines(of text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
    }

    /// `magnitude` ÷ 10^`places`, with exactly that many digits after the `.` and at least one before.
    static func decimal(_ sign: String, magnitude: UInt64, places: Int) -> String {
        let digits = String(magnitude)
        let padded = String(repeating: "0", count: max(0, places + 1 - digits.count)) + digits
        return "\(sign)\(padded.dropLast(places)).\(padded.suffix(places))"
    }

    // MARK: - Times

    /// The date of a Unix time, `YYYY-MM-DD`.
    static func date(seconds: UInt64) -> String {
        date(days: seconds / secondsPerDay)
    }

    /// The time of a Unix time, `HH:MM UTC`.
    static func time(seconds: UInt64) -> String {
        time(minutes: seconds % secondsPerDay / secondsPerMinute)
    }

    private static func time(minutes: UInt64) -> String {
        String(format: "%02d:%02d UTC", Int(minutes / minutesPerHour), Int(minutes % minutesPerHour))
    }

    private static func date(days: UInt64) -> String {
        // Any uint is a date; one past what Int64 can count is shown as the last that can.
        let (year, month, day) = civilDate(daysSinceEpoch: min(Int64(clamping: days), Int64.max - daysToEpoch))
        return String(format: "%04lld-%02lld-%02lld", year, month, day)
    }

    /// Proleptic Gregorian date of a day count (Howard Hinnant's `civil_from_days`).
    private static func civilDate(daysSinceEpoch days: Int64) -> (year: Int64, month: Int64, day: Int64) {
        let shifted = days + daysToEpoch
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

    // MARK: - Numbers and tables

    private static func number(_ value: CBORValue, of field: FormTemplate.Field) -> String {
        let sign: String
        let magnitude: UInt64
        switch value {
        case .unsigned(let number): (sign, magnitude) = ("", number)
        case .negative(let number): (sign, magnitude) = ("-", number.magnitude)
        default: return plain(value)
        }
        let digits = field.scale.map { decimal(sign, magnitude: magnitude, places: $0) } ?? "\(sign)\(magnitude)"
        return field.unit.map { "\(digits) \($0)" } ?? digits
    }

    /// The columns' labels, then a line for each row, an empty cell where the row has none.
    private static func table(_ value: CBORValue, columns: [FormTemplate.Field]) -> String {
        var lines = [columns.map(\.label).joined(separator: cellSeparator)]
        for row in value.arrayValue ?? [] {
            var line = columns
                .map { column in row[UInt64(column.n)].map { Self.value($0, of: column) } ?? "" }
                .joined(separator: cellSeparator)
            while line.hasSuffix(" ") { line.removeLast() }
            lines.append(line)
        }
        return lines.joined(separator: lineBreak)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
