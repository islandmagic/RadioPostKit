// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit

/// A gateway's record in a list (RP-5 §4.4). Every member is kept as written, so what a later
/// version adds (RP-7 `forwarding`, a channel's `scan_s`) is not lost.
public struct GatewayRecord: Sendable, Hashable {
    public let members: [String: JSONValue]
    public let callsign: String

    public init?(_ value: JSONValue) {
        guard let members = value.object, let callsign = value["callsign"]?.string else { return nil }
        self.members = members
        self.callsign = callsign
    }

    public var operatorCallsign: String? { members["operator"]?.string }
    public var grid: String? { members["grid"]?.string }
    public var place: String? { members["place"]?.string }
    /// When it listens, for people (RP-5 §4.4); free text.
    public var hours: String? { members["hours"]?.string }
    public var internet: Bool? { members["internet"]?.bool }
    /// When the record last changed.
    public var updated: UInt64? { members["updated"]?.uint }
    /// When the gateway last reached its post office, to the minute. An old one with `internet` true
    /// says it may be cut off, not that it is gone: it still serves by radio (RP-5 §4.4).
    public var seen: UInt64? { members["seen"]?.uint }
    /// Where its antennas are; `nil` when `grid` says.
    public var site: GatewaySite? { members["site"].flatMap(GatewaySite.init) }
    /// When it listens, for programs; `nil` when `hours` says, for people.
    public var listens: [ListeningWindow]? {
        let windows = (members["listens"]?.array ?? []).compactMap(ListeningWindow.init)
        return windows.isEmpty ? nil : windows
    }
    /// Whether it listens at `now`, in Unix seconds, and when that changes.
    public func listening(at now: UInt64) -> ListeningState {
        ListeningState(windows: listens ?? [], now: now)
    }

    /// The record as JSON.
    public var json: JSONValue { .object(members) }

    /// The channels whose modem the caller knows: a reader ignores a channel whose `modem` it does
    /// not know, since a modem may have been added after the reader was written (RP-5 §4.4,
    /// RP-0 §9.4).
    public func channels(knownModems: Set<String>) -> [JSONValue] {
        (members["channels"]?.array ?? []).filter {
            $0["modem"]?.string.map(knownModems.contains) ?? false
        }
    }
}

/// `GET /gateways` (RP-5 §4.4).
public struct GatewayList: Sendable, Hashable {
    public var issued: UInt64
    public var gateways: [GatewayRecord]

    public init(issued: UInt64, gateways: [GatewayRecord]) {
        self.issued = issued
        self.gateways = gateways
    }

    /// Reads a verified payload; `malformed` when it is not a gateway list.
    public init(_ value: JSONValue) throws {
        guard let issued = value["issued"]?.uint, let records = value["gateways"]?.array else {
            throw OfficeError.document(.malformed)
        }
        self.issued = issued
        self.gateways = records.compactMap(GatewayRecord.init)
    }
}

/// A record with the domain of the post office that listed it (RP-5 §4.4).
public struct ListedGateway: Sendable, Hashable {
    public var record: GatewayRecord
    public var postOffice: String
    /// Listed by more than one post office, neither the home: a client keeps each record; a post
    /// office places no copies at it (RP-5 §4.4, §5.8).
    public var isAmbiguous: Bool

    /// The record with `post_office`, as `vectors/gateway-lists.json` writes it.
    public var json: JSONValue {
        var members = record.members
        members["post_office"] = .string(postOffice)
        return .object(members)
    }
}

/// Why a post office's list is not in the result (vectors/gateway-lists.json `left_out`).
public enum LeftOutReason: Sendable, Hashable {
    /// No answer, or no list in it.
    case unreachable
    /// An answer that does not verify, or is not a list: `malformed` or `signature-invalid`.
    case invalid(ErrorCode)

    public var name: String {
        switch self {
        case .unreachable: "unreachable"
        case .invalid(let code): code.name
        }
    }
}

/// A client's gateway list, read from its home's list and those of the post offices the home names
/// (RP-5 §4.4).
public struct GatewayListResult: Sendable, Hashable {
    /// The home's records first, then each other list's, in the order of `/post-offices`.
    public var gateways: [ListedGateway]
    /// Callsigns in more than one list, none the home's.
    public var ambiguous: Set<String>
    /// The APIs asked, in order, each once.
    public var fetched: [String]
    /// The lists not taken, by the domain of the entry that named the API.
    public var leftOut: [String: LeftOutReason]
}

public enum GatewayListMerge {
    /// RP-5 §4.4: a list that names a callsign twice counts once, by its first record.
    private static func firstPerCallsign(_ gateways: [GatewayRecord]) -> [GatewayRecord] {
        var seen = Set<String>()
        var kept: [GatewayRecord] = []
        for record in gateways where seen.insert(record.callsign).inserted {
            kept.append(record)
        }
        return kept
    }

    /// RP-5 §4.4: the home's records, then each other list's, each list keeping the first of a
    /// repeated callsign. A callsign the home lists comes only from the home. Otherwise one in lists
    /// of more than one post office is ambiguous.
    public static func merge(
        homeDomain: String,
        homeGateways: [GatewayRecord],
        others: [(domain: String, gateways: [GatewayRecord])]
    ) -> (gateways: [ListedGateway], ambiguous: Set<String>) {
        let home = firstPerCallsign(homeGateways)
        let homeCallsigns = Set(home.map(\.callsign))
        var listers: [String: Set<String>] = [:]
        for list in others {
            for record in firstPerCallsign(list.gateways) where !homeCallsigns.contains(record.callsign) {
                listers[record.callsign, default: []].insert(list.domain)
            }
        }
        let ambiguous = Set(listers.filter { $0.value.count > 1 }.keys)

        var merged = home.map {
            ListedGateway(record: $0, postOffice: homeDomain, isAmbiguous: false)
        }
        for list in others {
            for record in firstPerCallsign(list.gateways) where !homeCallsigns.contains(record.callsign) {
                merged.append(ListedGateway(
                    record: record,
                    postOffice: list.domain,
                    isAmbiguous: ambiguous.contains(record.callsign)
                ))
            }
        }
        return (merged, ambiguous)
    }
}

/// Reads the gateway lists of the post offices a home names (RP-5 §4.4).
public struct GatewayListReader: Sendable {
    /// The client of the API at a base URL.
    public typealias ClientProvider = @Sendable (_ api: String) -> OfficeClient

    private let clients: ClientProvider

    public init(clients: @escaping ClientProvider) {
        self.clients = clients
    }

    /// `homeGateways` is the home's own list, already checked as RP-1 §7.2 says. With `listed`, only
    /// that list is taken: the home lets no other gateway in (RP-5 §2). Each API is asked once, in
    /// the order `postOffices` names them; a list that does not verify or does not come is left out.
    /// Throws only `CancellationError`.
    public func read(
        homeDomain: String,
        homeGateways: [GatewayRecord],
        policy: GatewayPolicy,
        postOffices: PostOfficeList
    ) async throws -> GatewayListResult {
        var fetched: [String] = []
        var leftOut: [String: LeftOutReason] = [:]
        var others: [(domain: String, gateways: [GatewayRecord])] = []

        if policy == .any {
            for source in Self.sources(of: postOffices, excluding: homeDomain) {
                try Task.checkCancellation()
                fetched.append(source.api)
                do {
                    let list = try await gatewayList(of: source)
                    others.append((source.domain, list.gateways))
                } catch let reason as LeftOutReason.Failure {
                    for domain in source.domains { leftOut[domain] = reason.reason }
                }
            }
        }
        let merged = GatewayListMerge.merge(
            homeDomain: homeDomain, homeGateways: homeGateways, others: others
        )
        return GatewayListResult(
            gateways: merged.gateways,
            ambiguous: merged.ambiguous,
            fetched: fetched,
            leftOut: leftOut
        )
    }

    /// An API and what is known of it: the entries of the same `api` are one source, the first
    /// domain naming it (RP-5 §4.3: several domains, the same `api`).
    struct Source {
        var api: String
        var domains: [String]
        var keys: [String: Data]

        var domain: String { domains[0] }
    }

    static func sources(of list: PostOfficeList, excluding homeDomain: String) -> [Source] {
        var sources: [Source] = []
        for entry in list.entries where entry.domain != homeDomain {
            if let index = sources.firstIndex(where: { $0.api == entry.api }) {
                sources[index].domains.append(entry.domain)
                sources[index].keys.merge(entry.keysByID) { first, _ in first }
            } else {
                sources.append(Source(api: entry.api, domains: [entry.domain], keys: entry.keysByID))
            }
        }
        return sources
    }

    /// Checked with a key of the entry, or one the post office's info document adds, signed by one
    /// of the entry's (RP-1 §7.2). An info document that does not come or verify adds nothing.
    private func gatewayList(of source: Source) async throws -> GatewayList {
        let client = clients(source.api)
        let infoJWS = try? await client.fetchSigned(OfficeClient.infoPath)
        try Task.checkCancellation()
        let accepted = JWS.acceptedKeys(dns: source.keys, infoJWS: infoJWS)
        do {
            return try await client.gateways(acceptedKeys: accepted)
        } catch OfficeError.document(let code) {
            throw LeftOutReason.Failure(reason: .invalid(code))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LeftOutReason.Failure(reason: .unreachable)
        }
    }
}

extension LeftOutReason {
    /// A list left out, as it travels from the fetch to the reader.
    struct Failure: Error {
        var reason: LeftOutReason
    }
}
