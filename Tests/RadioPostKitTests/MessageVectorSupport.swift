// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostVectors
import Testing

/// Turns the named fields of `messages.json` into CBOR, as `message_map` does in the reference.
///
/// Names are RP-2 §2's; a name ending in `_hex` holds bytes; a number names a CBOR key.
enum MessageVectorSupport {
    struct Entry {
        let name: String
        let fields: [String: Any]
        let canonicalHex: String
        let contentIDHex: String
        let contentIDText: String
        let air: [[String: Any]]
    }

    private static let keys: [String: UInt64] = [
        "v": 1, "from": 2, "to": 3, "cc": 4, "date": 5, "subject": 6, "body": 7,
        "files": 8, "priority": 9, "reply_to": 10, "flags": 11, "held": 12, "form": 13,
    ]

    static func entries() throws -> [Entry] {
        let root = try VectorLoader.json(named: "messages") as! [String: Any]
        return (root["messages"] as! [[String: Any]]).map {
            Entry(
                name: $0["name"] as! String,
                fields: $0["fields"] as! [String: Any],
                canonicalHex: $0["canonical_hex"] as! String,
                contentIDHex: $0["content_id_hex"] as! String,
                contentIDText: $0["content_id_text"] as! String,
                air: $0["air"] as! [[String: Any]]
            )
        }
    }

    static func entry(named name: String) throws -> Entry {
        try #require(try entries().first { $0.name == name })
    }

    static func root() throws -> [String: Any] {
        try VectorLoader.json(named: "messages") as! [String: Any]
    }

    static func cbor(fields: [String: Any]) -> CBORValue {
        var map: [CBORValue: CBORValue] = [:]
        for (name, value) in fields {
            let (key, converted) = field(name: name, value: value)
            map[key] = converted
        }
        return .map(map)
    }

    static func message(_ entry: Entry) throws -> Message {
        try Message(cbor: cbor(fields: entry.fields))
    }

    private static func field(name: String, value: Any) -> (CBORValue, CBORValue) {
        if let key = keys[name] {
            return (.unsigned(key), convert(name: name, value: value))
        }
        if name.hasSuffix("_hex"), let key = keys[String(name.dropLast(4))] {
            return (.unsigned(key), .bytes(Data(hexString: value as! String)!))
        }
        return (.unsigned(UInt64(name)!), convert(name: name, value: value))
    }

    private static func convert(name: String, value: Any) -> CBORValue {
        switch name {
        case "files": return .array((value as! [[String: Any]]).map { file($0) })
        case "held": return .array((value as! [[String: Any]]).map { held($0) })
        case "form": return form(value as! [String: Any])
        default: return plain(value)
        }
    }

    private static func file(_ item: [String: Any]) -> CBORValue {
        [
            1: plain(item["name"]!),
            2: plain(item["type"]!),
            3: .bytes(Data(hexString: item["data_hex"] as! String)!),
        ]
    }

    private static func held(_ item: [String: Any]) -> CBORValue {
        var map: [CBORValue: CBORValue] = [
            1: plain(item["name"]!),
            2: plain(item["type"]!),
            3: plain(item["size"]!),
            4: .bytes(Data(hexString: item["ref_hex"] as! String)!),
        ]
        if let tooLarge = item["too_large"] { map[5] = plain(tooLarge) }
        return .map(map)
    }

    private static func form(_ item: [String: Any]) -> CBORValue {
        let values = item["values"] as! [String: Any]
        return [
            1: .bytes(Data(hexString: item["template_hex"] as! String)!),
            2: .map(Dictionary(uniqueKeysWithValues: values.map { (.unsigned(UInt64($0.key)!), plain($0.value)) })),
        ]
    }

    /// JSON to CBOR: text, integers, bools, arrays of them, and maps keyed by number (a form's rows).
    static func plain(_ value: Any) -> CBORValue {
        switch value {
        case let string as String:
            return .text(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .int(number.intValue)
        case let array as [Any]:
            return .array(array.map(plain))
        case let map as [String: Any]:
            return .map(Dictionary(uniqueKeysWithValues: map.map { (.unsigned(UInt64($0.key)!), plain($0.value)) }))
        default:
            fatalError("unexpected JSON value \(value)")
        }
    }
}
