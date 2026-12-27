// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing
@testable import RadioPostModem

@Suite("RP-3 §8 silence")
struct SilenceTests {
    @Test("only bytes or receiving hold off the silence")
    func onlyBytesOrReceivingHoldOffTheSilence() {
        // Whole seconds avoid binary float noise on `TimeInterval` comparisons.
        let quiet: TimeInterval = 40
        var silence = Silence(at: 0)
        let receiving: (Bool) -> RPMIEvent = { now in
            .quality(RPMIQuality(receiving: now))
        }

        silence.heard(.busy(false), at: quiet)
        silence.heard(receiving(false), at: quiet)
        #expect(silence.isOver(quiet: quiet, at: quiet), "busy and not receiving restart nothing")

        silence.heard(.quality(RPMIQuality(snrDB: 12)), at: quiet)
        #expect(silence.isOver(quiet: quiet, at: quiet), "a quality that does not say restarts nothing")

        silence.heard(receiving(true), at: quiet)
        #expect(!silence.isOver(quiet: quiet, at: quiet * 2), "held while the modem receives")

        silence.heard(receiving(false), at: quiet * 2)
        #expect(!silence.isOver(quiet: quiet, at: quiet * 2), "counted afresh once it stops")
        #expect(silence.isOver(quiet: quiet, at: quiet * 3))

        silence.heard(.received(link: "c1", data: Data([1])), at: quiet * 3)
        #expect(!silence.isOver(quiet: quiet, at: quiet * 3), "bytes restart it")
    }

    @Test("a carrier ends the link after quiet with nothing arriving")
    func carrierEndsOnSilence() throws {
        var carrier = Carrier(
            engine: try TranscriptEngine.session("session-01", side: .client),
            call: 1,
            quiet: 10
        )
        let connected = RPMIEvent.connected(
            id: 1,
            link: RPMILink(
                link: "c1", remote: "N1CALL-10", local: "KK4ODA",
                direction: .outgoing, bandwidth: 2300
            )
        )
        _ = carrier.handle(connected, at: 0)
        #expect(carrier.link == "c1")
        #expect(!carrier.isEnded)

        let step = carrier.handle(.busy(false), at: 10)
        #expect(carrier.ending == .silence)
        #expect(step.requests.contains(.disconnect(link: "c1")))
        #expect(carrier.link == nil)
    }
}
