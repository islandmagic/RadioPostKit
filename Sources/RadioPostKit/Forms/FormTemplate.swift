// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation

/// A template could not be read (RP-2 §8.1).
public struct FormTemplateError: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    /// The number of the field that breaks a rule; for a column, of its `rows` field.
    public let field: Int?

    public init(_ reason: String, field: Int? = nil) {
        self.reason = reason
        self.field = field
    }

    public var description: String { field.map { "field \($0): \(reason)" } ?? reason }
}

/// A form's template: its name and fields (RP-2 §8.1).
///
/// Read from the JSON RadioPost publishes in `forms/`, with the type and `bound` by name, or from
/// its CBOR encoding. Unknown JSON members are ignored (RP-0 §4.2); an unknown CBOR key is refused,
/// since the fingerprint covers it.
public struct FormTemplate: Sendable, Hashable, Codable {
    public static let fingerprintByteCount = 8
    public static let fieldNumbers = 1...255
    /// How many choices a `multi` field may have: one for each bit of its value.
    public static let multiChoiceCounts = 1...64
    /// How many decimal places a `number` may have.
    public static let scales = 1...9

    /// A field's type (RP-2 §8.1), by its published name; the number is the CBOR value.
    public enum FieldType: String, Sendable, Hashable, Codable, CaseIterable {
        case line
        case text
        case date
        case time
        case number
        case choice
        case check
        case position
        case datetime
        case multi
        case rows
        case heading

        public var number: UInt64 {
            switch self {
            case .line: return 0
            case .text: return 1
            case .date: return 2
            case .time: return 3
            case .number: return 4
            case .choice: return 5
            case .check: return 6
            case .position: return 7
            case .datetime: return 8
            case .multi: return 9
            case .rows: return 10
            case .heading: return 11
            }
        }
    }

    /// What a bound field takes from the message (RP-2 §8.1).
    public enum Bound: String, Sendable, Hashable, Codable, CaseIterable {
        case subject
        case date
        case time

        public var number: UInt64 {
            switch self {
            case .subject: return 1
            case .date: return 2
            case .time: return 3
            }
        }
    }

    /// A field, or a column of a `rows` field (RP-2 §8.1).
    public struct Field: Sendable, Hashable, Codable {
        public var n: Int
        public var label: String
        public var type: FieldType
        public var required: Bool
        public var choices: [String]?
        public var bound: Bound?
        /// The most code points of a `line` or `text` value; the most rows of a `rows` value.
        public var max: Int?
        /// A `number`'s decimal places: the value is the integer divided by 10 to that power.
        public var scale: Int?
        /// A `number`'s unit, shown after it.
        public var unit: String?
        /// A `rows` field's columns, in the order shown.
        public var columns: [Field]?

        public init(
            n: Int,
            label: String,
            type: FieldType,
            required: Bool = false,
            choices: [String]? = nil,
            bound: Bound? = nil,
            max: Int? = nil,
            scale: Int? = nil,
            unit: String? = nil,
            columns: [Field]? = nil
        ) {
            self.n = n
            self.label = label
            self.type = type
            self.required = required
            self.choices = choices
            self.bound = bound
            self.max = max
            self.scale = scale
            self.unit = unit
            self.columns = columns
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.n = try container.decode(Int.self, forKey: .n)
            self.label = try container.decode(String.self, forKey: .label)
            self.type = try container.decode(FieldType.self, forKey: .type)
            self.required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
            self.choices = try container.decodeIfPresent([String].self, forKey: .choices)
            self.bound = try container.decodeIfPresent(Bound.self, forKey: .bound)
            self.max = try container.decodeIfPresent(Int.self, forKey: .max)
            self.scale = try container.decodeIfPresent(Int.self, forKey: .scale)
            self.unit = try container.decodeIfPresent(String.self, forKey: .unit)
            self.columns = try container.decodeIfPresent([Field].self, forKey: .columns)
        }

        /// A member not set is left out; `required` is written only when `true` (RP-2 §8.1).
        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(n, forKey: .n)
            try container.encode(label, forKey: .label)
            try container.encode(type, forKey: .type)
            if required { try container.encode(required, forKey: .required) }
            try container.encodeIfPresent(choices, forKey: .choices)
            try container.encodeIfPresent(bound, forKey: .bound)
            try container.encodeIfPresent(max, forKey: .max)
            try container.encodeIfPresent(scale, forKey: .scale)
            try container.encodeIfPresent(unit, forKey: .unit)
            try container.encodeIfPresent(columns, forKey: .columns)
        }

        private enum CodingKeys: String, CodingKey {
            case n, label, type, required, choices, bound, max, scale, unit, columns
        }

        /// Reads the CBOR map. What it lets through unchecked, such as a `required` of `false`,
        /// does not encode back to the same bytes, which `FormTemplate.init(encoding:)` checks.
        fileprivate init(cbor: CBORValue) throws(FormTemplateError) {
            guard let map = cbor.mapValue,
                map.keys.allSatisfy({ $0.uint.map(Self.keys.contains) ?? false }),
                let n = cbor[1]?.integer,
                let label = cbor[2]?.stringValue,
                let number = cbor[3]?.uint,
                let type = FieldType.allCases.first(where: { $0.number == number })
            else { throw FormTemplateError("not a field") }
            var columns: [Field]?
            if let list = cbor[10]?.arrayValue {
                columns = []
                for column in list { columns?.append(try Field(cbor: column)) }
            }
            self.init(
                n: n,
                label: label,
                type: type,
                required: cbor[4]?.boolValue ?? false,
                choices: cbor[5]?.arrayValue?.compactMap(\.stringValue),
                bound: cbor[6]?.uint.flatMap { number in Bound.allCases.first { $0.number == number } },
                max: cbor[7]?.integer,
                scale: cbor[8]?.integer,
                unit: cbor[9]?.stringValue,
                columns: columns
            )
        }

        /// The keys of a field's CBOR map.
        private static let keys: ClosedRange<UInt64> = 1...10

        /// RP-2 §8.1 field map; absent members are left out.
        var cbor: CBORValue {
            var map: [CBORValue: CBORValue] = [
                1: .unsigned(UInt64(n)),
                2: .text(label),
                3: .unsigned(type.number),
            ]
            if required { map[4] = .bool(true) }
            if let choices { map[5] = .array(choices.map(CBORValue.text)) }
            if let bound { map[6] = .unsigned(bound.number) }
            if let max { map[7] = .unsigned(UInt64(max)) }
            if let scale { map[8] = .unsigned(UInt64(scale)) }
            if let unit { map[9] = .text(unit) }
            if let columns { map[10] = .array(columns.map(\.cbor)) }
            return .map(map)
        }
    }

    public var name: String
    public var note: String?
    public var fields: [Field]

    public init(name: String, note: String? = nil, fields: [Field]) throws {
        self.name = name
        self.note = note
        self.fields = fields
        try validate()
    }

    /// Read a template from its JSON (`forms/*.json`).
    public init(json: Data) throws {
        do {
            self = try JSONDecoder().decode(FormTemplate.self, from: json)
        } catch let error as FormTemplateError {
            throw error
        } catch {
            throw FormTemplateError("not a template: \(error)")
        }
    }

    /// Reads a template from its deterministic CBOR encoding (RP-2 §8.3, RP-5 §6.8).
    ///
    /// Only bytes this template encodes to again are taken, so its fingerprint is that of the bytes.
    public init(encoding: Data) throws(FormTemplateError) {
        let value: CBORValue
        do {
            value = try CBOR.decode(encoding)
        } catch {
            throw FormTemplateError("not deterministic CBOR: \(error)")
        }
        guard let map = value.mapValue,
            map.keys.allSatisfy({ $0.uint.map(Self.keys.contains) ?? false }),
            let name = value[1]?.stringValue,
            let list = value[2]?.arrayValue
        else { throw FormTemplateError("not a template's map") }
        var fields: [Field] = []
        for field in list { fields.append(try Field(cbor: field)) }
        self.name = name
        self.note = value[3]?.stringValue
        self.fields = fields
        try validate()
        guard canonicalEncoding == encoding else {
            throw FormTemplateError("not written as a template is")
        }
    }

    /// The keys of a template's CBOR map.
    private static let keys: ClosedRange<UInt64> = 1...3

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.fields = try container.decode([Field].self, forKey: .fields)
        try validate()
    }

    // MARK: - Encoding and fingerprint (RP-2 §8.1)

    /// The template as the CBOR map RP-2 §8.1 defines.
    public var cbor: CBORValue {
        var map: [CBORValue: CBORValue] = [
            1: .text(name),
            2: .array(fields.map(\.cbor)),
        ]
        if let note { map[3] = .text(note) }
        return .map(map)
    }

    /// The template's deterministic CBOR encoding.
    public var canonicalEncoding: Data {
        CBOR.encode(cbor)
    }

    /// The first 8 bytes of SHA-256 of the canonical encoding.
    public var fingerprint: Data {
        Data(SHA256.hash(data: canonicalEncoding).prefix(Self.fingerprintByteCount))
    }

    public func field(numbered n: UInt64) -> Field? {
        fields.first { UInt64($0.n) == n }
    }

    // MARK: - Checks

    /// The rules of RP-2 §8.1. The reasons are those of `vectors/forms.json` where it has one.
    private func validate() throws(FormTemplateError) {
        try Self.checkNumbers(fields, of: nil)
        for field in fields {
            try Self.check(field, in: field.n)
            for column in field.columns ?? [] {
                try Self.checkColumn(column, in: field.n)
            }
        }
    }

    /// Numbers are 1 to 255, each used once in the template, or among a field's columns.
    private static func checkNumbers(_ fields: [Field], of parent: Int?) throws(FormTemplateError) {
        var seen = Set<Int>()
        for field in fields {
            guard fieldNumbers.contains(field.n) else {
                throw FormTemplateError("a number that is not 1 to 255", field: parent ?? field.n)
            }
            guard seen.insert(field.n).inserted else {
                throw FormTemplateError("a number used twice", field: parent ?? field.n)
            }
        }
    }

    /// The rules a field and a column share. `number` is the field's, also for its column.
    private static func check(_ field: Field, in number: Int) throws(FormTemplateError) {
        func require(_ kept: Bool, _ reason: String) throws(FormTemplateError) {
            if !kept { throw FormTemplateError(reason, field: number) }
        }
        let choiceCount = field.choices?.count ?? 0
        switch field.type {
        case .heading:
            try require(
                !field.required && field.choices == nil && field.bound == nil && field.max == nil,
                "a heading with required, choices, bound or max"
            )
        case .choice:
            try require(choiceCount > 0, "a choice field without choices")
        case .multi:
            try require(multiChoiceCounts.contains(choiceCount), "a multi field without 1 to 64 choices")
        default:
            try require(field.choices == nil, "choices on a field that is neither choice nor multi")
        }
        if field.type != .number {
            try require(
                field.scale == nil && field.unit == nil,
                "a scale or a unit on a field that is not a number"
            )
        }
        if let scale = field.scale {
            try require(scales.contains(scale), "a scale that is not 1 to 9")
        }
        if field.type == .rows {
            try require(!(field.columns ?? []).isEmpty, "a rows field without columns")
            try checkNumbers(field.columns ?? [], of: number)
        } else {
            try require(field.columns == nil, "columns on a field that is not rows")
        }
        try require((field.max ?? 0) >= 0, "a negative max")
    }

    /// A column is a field of any type but `text`, `rows` and `heading`, and is never bound.
    private static func checkColumn(_ column: Field, in number: Int) throws(FormTemplateError) {
        switch column.type {
        case .text, .rows, .heading:
            throw FormTemplateError("a column of type \(column.type.rawValue)", field: number)
        default:
            break
        }
        if column.bound != nil { throw FormTemplateError("a bound column", field: number) }
        try check(column, in: number)
    }
}
