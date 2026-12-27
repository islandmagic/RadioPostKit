// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

let radiopostAPI = "https://po.radiopost.org/rp/v1"
let hampostAPI = "https://po.hampost.org/rp/v1"
let bearerPrefix = "Bearer "

extension JSONValue {
    /// A value read by `JSONSerialization` (the vector loader), as a `JSONValue` to compare as values.
    init(vector any: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed])
        guard let value = JSONValue.parse(data) else { throw VectorError.badShape("not JSON") }
        self = value
    }

    /// Without the members written for people (`title`, `text`), which need not match (vectors/README).
    var forPeopleRemoved: JSONValue {
        switch self {
        case .object(let members):
            .object(members.filter { $0.key != "title" && $0.key != "text" }.mapValues(\.forPeopleRemoved))
        case .array(let items):
            .array(items.map(\.forPeopleRemoved))
        default:
            self
        }
    }
}

/// Signs by finding, among the vector's signatures, the one that verifies over the kit's signed
/// input: CryptoKit signatures may be hedged (docs/SPEC_NOTES.md).
struct ReplaySigner: Signer {
    struct NoMatchingSignature: Error {}

    let publicKey: Data
    let signatures: [Data]

    func sign(_ message: Data) throws -> Data {
        let verifier = Ed25519.Verifier()
        guard let match = signatures.first(where: {
            verifier.verify(signature: $0, over: message, publicKey: publicKey)
        }) else {
            throw NoMatchingSignature()
        }
        return match
    }
}

/// The test keys (keys.json), and what the replays need of them.
struct OfficeWorld {
    let seeds: [String: Data]
    let labelByPublicKey: [Data: String]
    let publicKeyByKeyID: [String: Data]

    init() throws {
        var seeds: [String: Data] = [:]
        var labels: [Data: String] = [:]
        var byKeyID: [String: Data] = [:]
        let keys = try VectorLoader.json(named: "keys") as! [String: Any]
        for key in keys["keys"] as! [[String: Any]] {
            let label = key["label"] as! String
            let seed = try #require(Data(hexString: key["seed_hex"] as! String))
            let publicKey = try #require(Data(hexString: key["public_hex"] as! String))
            seeds[label] = seed
            labels[publicKey] = label
            byKeyID[key["kid_hex"] as! String] = publicKey
        }
        self.seeds = seeds
        self.labelByPublicKey = labels
        self.publicKeyByKeyID = byKeyID
    }

    func signer(forPublicKey publicKey: Data) throws -> Ed25519.PrivateKeySigner {
        let label = try #require(labelByPublicKey[publicKey], "a test key for this public key")
        return try Ed25519.PrivateKeySigner(seed: seeds[label]!)
    }

    /// A signer for the key with this public key that returns the vector's `signature`.
    func replaySigner(forPublicKey publicKey: Data, signature: Data) -> ReplaySigner {
        ReplaySigner(publicKey: publicKey, signatures: [signature])
    }

    func signer(label: String) throws -> Ed25519.PrivateKeySigner {
        try Ed25519.PrivateKeySigner(seed: seeds[label]!)
    }

    func publicKey(label: String) throws -> Data {
        try signer(label: label).publicKey
    }

    /// The keys in DNS a vector names by key ID (`dns_kids`).
    func dnsKeys(kids: [String]) throws -> [String: Data] {
        var keys: [String: Data] = [:]
        for kid in kids {
            guard let key = publicKeyByKeyID[kid] else { throw VectorError.badShape("no key \(kid) in keys.json") }
            keys[kid] = key
        }
        return keys
    }
}

/// One request of a vector and the answer to it (api-exchanges.json: "Each exchange is one HTTPS
/// request to the post office at its clock").
struct Exchange {
    let at: UInt64
    let who: String
    let method: String
    let path: String
    let authorization: String?
    var body: JSONValue?
    let status: Int
    let answer: JSONValue?

    init?(_ entry: [String: Any]) throws {
        guard let request = entry["request"] as? [String: Any],
              let response = entry["response"] as? [String: Any]
        else {
            return nil
        }
        self.at = UInt64(entry["at"] as! Int)
        self.who = entry["who"] as! String
        self.method = request["method"] as! String
        self.path = request["path"] as! String
        self.authorization = request["authorization"] as? String
        self.body = try request["body"].map { try JSONValue(vector: $0) }
        self.status = response["status"] as! Int
        let answer = try response["body"].map { try JSONValue(vector: $0) }
        self.answer = answer == .null ? nil : answer
    }

    var token: String? {
        authorization.map { String($0.dropFirst(bearerPrefix.count)) }
    }

    var response: HTTPResponse {
        HTTPResponse(status: status, headers: [:], body: answer?.serialized() ?? Data())
    }

    /// This exchange with the addresses under `members` of its body in lowercase, as this client
    /// sends them (RP-0 §6.2). A vector may write capitals to show that the post office folds them.
    func addressesLowercased(_ members: [String]) -> Exchange {
        guard case .object(var object)? = body else { return self }
        for member in members {
            switch object[member] {
            case .string(let text): object[member] = .string(Address.lowercased(text))
            case .array(let items): object[member] = .array(items.map { $0.string.map { .string(Address.lowercased($0)) } ?? $0 })
            default: break
            }
        }
        var copy = self
        copy.body = .object(object)
        return copy
    }

    /// The exchanges of a list of vector entries (notes and other entries are left out).
    static func list(_ entries: [[String: Any]]) throws -> [Exchange] {
        try entries.compactMap { try Exchange($0) }
    }
}

/// Answers the requests of the exchanges it is given, in order, and records any request that is not
/// the next one: the client must send what the vector shows (compared as JSON values).
actor ReplayTransport: HTTPTransport {
    private var expected: [Exchange]
    private(set) var mismatches: [String] = []

    init(_ exchanges: [Exchange]) {
        self.expected = exchanges
    }

    var isDrained: Bool { expected.isEmpty }

    func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
        guard !expected.isEmpty else {
            mismatches.append("unexpected \(method) \(path)")
            throw OfficeError.transport("no exchange left")
        }
        let exchange = expected.removeFirst()
        let sent = headers.first { $0.key.lowercased() == "authorization" }?.value
        if method != exchange.method { mismatches.append("method \(method) for \(exchange.method) \(exchange.path)") }
        if path != exchange.path { mismatches.append("path \(path) for \(exchange.path)") }
        if sent != exchange.authorization { mismatches.append("authorization \(sent ?? "none") at \(exchange.path)") }
        let sentBody = body.flatMap { JSONValue.parse($0) }
        if sentBody != exchange.body {
            mismatches.append("body \(String(describing: sentBody)) for \(String(describing: exchange.body))")
        }
        return exchange.response
    }
}

/// Answers by path, for fetching documents.
struct ServedTransport: HTTPTransport {
    let served: [String: String]

    func request(method: String, path: String, headers: [String: String], body: Data?) async throws -> HTTPResponse {
        guard let text = served[path] else { throw OfficeError.transport("no answer at \(path)") }
        return HTTPResponse(status: 200, headers: ["content-type": "application/jose"], body: Data(text.utf8))
    }
}
