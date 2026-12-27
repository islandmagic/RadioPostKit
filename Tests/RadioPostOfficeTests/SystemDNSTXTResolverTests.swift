// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import RadioPostOffice
import Testing

@Suite("SystemDNSTXTResolver helpers")
struct SystemDNSTXTResolverTests {
    @Test("constructing the system resolver does not hit the network")
    func construct() {
        _ = SystemDNSTXTResolver()
    }

    @Test("empty RDATA is an empty string")
    func emptyRData() {
        #expect(DNSTXTRdata.string(fromRData: []) == "")
    }

    @Test("a single character-string is returned as-is")
    func singleString() {
        let text = "v=RP1; t=api; url=https://po.example/rp/v1"
        var bytes: [UInt8] = [UInt8(text.utf8.count)]
        bytes.append(contentsOf: text.utf8)
        #expect(DNSTXTRdata.string(fromRData: bytes) == text)
    }

    @Test("multiple character-strings in one RR are concatenated")
    func multiString() {
        let first = "v=RP1; t=api; url=https://po.example/"
        let second = "rp/v1"
        var bytes: [UInt8] = [UInt8(first.utf8.count)]
        bytes.append(contentsOf: first.utf8)
        bytes.append(UInt8(second.utf8.count))
        bytes.append(contentsOf: second.utf8)
        #expect(DNSTXTRdata.string(fromRData: bytes) == first + second)
    }

    @Test("truncated length prefix is invalid")
    func truncated() {
        #expect(DNSTXTRdata.string(fromRData: [5, 0x61, 0x62]) == nil)
        #expect(DNSTXTRdata.string(fromRData: [3, 0x61]) == nil)
    }
}
