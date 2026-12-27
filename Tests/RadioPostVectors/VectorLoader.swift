// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Loads RadioPost test-vector JSON from the package fixtures.
public enum VectorLoader {
    public static func data(named name: String) throws -> Data {
        let url = try url(named: name, subdirectory: "vectors", ext: "json")
        return try Data(contentsOf: url)
    }

    public static func form(named name: String) throws -> Data {
        let url = try url(named: name, subdirectory: "forms", ext: "json")
        return try Data(contentsOf: url)
    }

    public static func json(named name: String) throws -> Any {
        let data = try data(named: name)
        return try JSONSerialization.jsonObject(with: data)
    }

    public static func formJSON(named name: String) throws -> Any {
        let data = try form(named: name)
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func url(named name: String, subdirectory: String, ext: String) throws -> URL {
        let candidates: [URL?] = [
            Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory),
            Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/\(subdirectory)"),
            Bundle.module.resourceURL.map { $0.appendingPathComponent("\(subdirectory)/\(name).\(ext)") },
            Bundle.module.resourceURL.map { $0.appendingPathComponent("Fixtures/\(subdirectory)/\(name).\(ext)") },
        ]
        if let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            return url
        }
        throw VectorError.missingFixture("\(subdirectory)/\(name).\(ext)")
    }
}

public enum VectorError: Error, CustomStringConvertible {
    case missingFixture(String)
    case badShape(String)

    public var description: String {
        switch self {
        case .missingFixture(let path): return "Missing fixture: \(path)"
        case .badShape(let detail): return "Unexpected vector shape: \(detail)"
        }
    }
}
