// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import RadioPostKit
import RadioPostOffice
import RadioPostVectors
import Testing

@Suite("RP-1 §7.1 finding a post office")
struct DNSLookupTests {
    private let keyRecord = "v=RP1; t=key; kid=fbbd5f5c; p=dmDCk1mTrS70nNg/yQuSYaxq1/AR6moPzpckQDM+XAY="
    private let apiRecord = "v=RP1; t=api; url=https://po.radiopost.org/rp/v1"

    @Test("the API and the keys come from the records, those to ignore are ignored")
    func records() async throws {
        let resolver = StaticDNSResolver(records: ["_radiopost.radiopost.org": [
            apiRecord, keyRecord, "v=RP2; t=api; url=https://other.example", "v=RP1; t=api; url=http://insecure.example",
        ]])
        let found = try await PostOfficeLookup(resolver: resolver).records(for: "RadioPost.org")
        #expect(found.api == radiopostAPI)
        let world = try OfficeWorld()
        #expect(found.keys == (try world.dnsKeys(kids: ["fbbd5f5c"])))
    }

    @Test("two API records naming different URLs leave the API unknown")
    func twoAPIs() async throws {
        let resolver = StaticDNSResolver(records: ["_radiopost.x.example": [
            apiRecord, "v=RP1; t=api; url=https://po.other.example/rp/v1",
        ]])
        let found = try await PostOfficeLookup(resolver: resolver).records(for: "x.example")
        #expect(found.api == nil)
    }

    @Test("the same API record twice is one")
    func sameAPITwice() async throws {
        let resolver = StaticDNSResolver(records: ["_radiopost.x.example": [apiRecord, apiRecord]])
        #expect(try await PostOfficeLookup(resolver: resolver).records(for: "x.example").api == radiopostAPI)
    }

    @Test("a client is made for the API, and a domain without one is an unknown post office")
    func office() async throws {
        let resolver = StaticDNSResolver(records: ["_radiopost.radiopost.org": [apiRecord, keyRecord]])
        let lookup = PostOfficeLookup(resolver: resolver)
        let found = try await lookup.office(for: "radiopost.org")
        #expect(found.client.baseURL == radiopostAPI)
        #expect(found.dnsKeys.keys.sorted() == ["fbbd5f5c"])
        await #expect(throws: OfficeError.document(.unknownPostOffice)) {
            _ = try await lookup.office(for: "nobody.example")
        }
    }

    @Test("the default resolver looks nothing up")
    func unavailable() async {
        await #expect(throws: DNSResolverError.unavailable) {
            _ = try await PostOfficeLookup().records(for: "radiopost.org")
        }
    }
}
