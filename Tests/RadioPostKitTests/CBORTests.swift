// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
import RadioPostKit
import RadioPostVectors

@Suite("RP-0 §4.1 CBOR")
struct CBORTests {
    @Test("valid encodings match cbor.json")
    func validEncodings() throws {
        let cases: [(String, CBORValue, String)] = [
            ("small integer", 23, "17"),
            ("one-byte integer", 24, "1818"),
            ("two-byte integer", 1000, "1903e8"),
            ("four-byte integer, a time", .unsigned(1_794_235_200), "1a6af1db40"),
            ("negative integer", -1000, "3903e7"),
            ("empty byte string", .bytes(Data()), "40"),
            (
                "12-byte content ID",
                .bytes(Data(hexString: "a3f9c27e15d0b84466e2c901")!),
                "4ca3f9c27e15d0b84466e2c901"
            ),
            ("text with non-ASCII", "Señal ☕", "6a5365c3b1616c20e29895"),
            ("booleans in an array", [true, false], "82f5f4"),
            (
                "map keys in byte order",
                [1: 0, 2: 0, 10: 0, 23: 0, 24: 0, 100: 0],
                "a6010002000a001700181800186400"
            ),
            (
                "text map keys after integer keys",
                [1: "a", "a": 1],
                "a2016161616101"
            ),
            (
                "shorter text keys first",
                ["a": 0, "c": 0, "bb": 0],
                "a361610061630062626200"
            ),
            (
                "nested",
                [
                    1: .array([1, .array([2, 3])]),
                    2: .map([1: .bytes(Data([0x01]))]),
                ],
                "a201820182020302a1014101"
            ),
        ]

        for (name, value, hex) in cases {
            let encoded = CBOR.encode(value)
            #expect(encoded.lowercaseHex == hex, Comment(rawValue: "encode \(name)"))
            let decoded = try CBOR.decode(Data(hexString: hex)!)
            #expect(CBOR.encode(decoded).lowercaseHex == hex, Comment(rawValue: "round-trip \(name)"))
        }
    }

    @Test("invalid encodings are refused", arguments: [
        "1817",
        "190064",
        "5f4101ff",
        "9f01ff",
        "a2020101",
        "a201010101",
        "f93c00",
        "c11a6912b240",
        "0101",
        "62c3",
        "61ff",
    ])
    func invalidEncodings(hex: String) {
        let data = Data(hexString: hex)!
        #expect(throws: CBORError.self) {
            _ = try CBOR.decode(data)
        }
    }

    /// Each names 2^64 - 1 or 2^31 - 1 items or bytes and holds none, then 100,000 nested lists.
    private static let hostile: [Data] = {
        let longest = [UInt8](repeating: 0xFF, count: 8)
        let heads: [UInt8] = [0x5B, 0x7B, 0x9B, 0xBB]
        var all = heads.map { Data([$0]) + Data(longest) }
        all.append(Data([0x9A, 0x7F, 0xFF, 0xFF, 0xFF]))
        all.append(Data(repeating: 0x81, count: 100_000) + Data([0x00]))
        return all
    }()

    @Test("lengths past the end and deep nesting are refused, not trusted (RP-0 §4.1)", arguments: hostile)
    func hostileLengths(_ bytes: Data) {
        #expect(throws: CBORError.self) { try CBOR.decode(bytes) }
    }

    @Test("a slice of a larger buffer decodes")
    func slice() throws {
        let bytes = Data([0x00, 0x82, 0x01, 0x02])
        #expect(try CBOR.decode(bytes.dropFirst()) == [1, 2])
    }

    @Test("cbor.json fixture loads")
    func fixtureLoads() throws {
        let root = try VectorLoader.json(named: "cbor") as! [String: Any]
        let valid = root["valid"] as! [[String: Any]]
        let invalid = root["invalid"] as! [[String: Any]]
        #expect(valid.count == 13)
        #expect(invalid.count == 11)
    }
}
