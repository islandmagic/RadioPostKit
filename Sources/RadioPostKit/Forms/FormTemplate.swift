// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import Foundation

/// A template could not be read (RP-2 §8.1).
public struct FormTemplateError: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String { reason }
}

/// A form's template: its name and fields (RP-2 §8.1).
///
/// Read from the JSON RadioPost publishes in `forms/`, with the type and `bound` by name.
/// Unknown JSON members are ignored (RP-0 §4.2).
public struct FormTemplate: Sendable, Hashable, Codable {
    public static let fingerprintByteCount = 8
    public static let fieldNumbers = 1...255

    /// A field's type (RP-2 §8.1), by its published name; the number is the CBOR value.
    public enum FieldType: String, Sendable, Hashable, Codable, CaseIterable {
        case line
        case text
        case date
        case time
        case number
        case choice
        case check

        public var number: UInt64 {
            switch self {
            case .line: return 0
            case .text: return 1
            case .date: return 2
            case .time: return 3
            case .number: return 4
            case .choice: return 5
            case .check: return 6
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

    public struct Field: Sendable, Hashable, Codable {
        public var n: Int
        public var label: String
        public var type: FieldType
        public var required: Bool
        public var choices: [String]?
        public var bound: Bound?
        public var max: Int?

        public init(
            n: Int,
            label: String,
            type: FieldType,
            required: Bool = false,
            choices: [String]? = nil,
            bound: Bound? = nil,
            max: Int? = nil
        ) {
            self.n = n
            self.label = label
            self.type = type
            self.required = required
            self.choices = choices
            self.bound = bound
            self.max = max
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
        }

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

    /// RP-2 §8.1: numbers 1 to 255 used once; a `choice` has choices; `max` only where it applies.
    private func validate() throws {
        var seen = Set<Int>()
        for field in fields {
            guard Self.fieldNumbers.contains(field.n) else {
                throw FormTemplateError("field number \(field.n) is not 1 to 255")
            }
            guard seen.insert(field.n).inserted else {
                throw FormTemplateError("field number \(field.n) is used twice")
            }
            if field.type == .choice, (field.choices ?? []).isEmpty {
                throw FormTemplateError("choice field \(field.n) has no choices")
            }
            if let max = field.max, max < 0 {
                throw FormTemplateError("field \(field.n) has a negative max")
            }
        }
    }
}
