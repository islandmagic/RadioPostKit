// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing
import RadioPostKit
import RadioPostVectors

@Test func packageLoads() throws {
    #expect(RadioPostKit.version == "0.1.0")
    let keys = try VectorLoader.data(named: "keys")
    #expect(!keys.isEmpty)
}
