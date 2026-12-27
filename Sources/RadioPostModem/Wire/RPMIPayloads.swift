// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

// What the events of RP-4 §5 carry. Each is a struct, not an enum case's own values, because RP-4
// adds members in MINOR versions: a new one then breaks no `switch`.

/// Why a call ended without a link (RP-4 §5 `failed`).
public struct RPMIFailure: Error, Sendable, Hashable {
    /// `timeout`, `refused`, `busy` or `aborted`.
    public var code: RPMIErrorCode
    public var text: String?
    /// Whether anything the station called sent was heard during the call; `nil` when the adapter
    /// cannot tell.
    public var heard: Bool?
    /// The strongest it was heard at.
    public var snrDB: Double?

    public init(code: RPMIErrorCode, text: String? = nil, heard: Bool? = nil, snrDB: Double? = nil) {
        self.code = code
        self.text = text
        self.heard = heard
        self.snrDB = snrDB
    }
}

/// What the modem knows about the path (RP-4 §5 `quality`).
public struct RPMIQuality: Sendable, Hashable {
    public var link: String?
    /// The last SNR this station heard the other at.
    public var snrDB: Double?
    public var rateBPS: Double?
    /// Whether it is receiving right now.
    public var receiving: Bool?
    /// The SNR the other station reports hearing this one at.
    public var peerSNRDB: Double?

    public init(
        link: String? = nil, snrDB: Double? = nil, rateBPS: Double? = nil, receiving: Bool? = nil,
        peerSNRDB: Double? = nil
    ) {
        self.link = link
        self.snrDB = snrDB
        self.rateBPS = rateBPS
        self.receiving = receiving
        self.peerSNRDB = peerSNRDB
    }
}

/// A broadcast heard (RP-4 §6).
public struct RPMIBroadcast: Sendable, Hashable {
    /// The callsign the modem heard the sender's station by.
    public var source: String
    public var data: Data
    public var snrDB: Double?
    /// The radio's dial when it was heard: where an answer to it belongs.
    public var dialHz: Int?

    public init(source: String, data: Data, snrDB: Double? = nil, dialHz: Int? = nil) {
        self.source = source
        self.data = data
        self.snrDB = snrDB
        self.dialHz = dialHz
    }
}

/// The adapter's `status` (RP-4 §4). The last four are the station's, each `nil` when the adapter
/// cannot say.
public struct RPMIStatus: Sendable, Hashable {
    public var listening: Bool
    public var callsigns: [String]
    public var busy: Bool
    public var links: [RPMILinkStatus]
    /// The radio's dial.
    public var dialHz: Int?
    /// The bandwidths, in hertz, a call to this host is answered in now.
    public var answers: [Int]?
    /// The dials the station scans, whichever host asked. A `tune` ends the scan.
    public var scanning: [Int]?
    /// The interval, in seconds, of a beacon the modem repeats by itself.
    public var beaconing: Int?

    public init(
        listening: Bool, callsigns: [String], busy: Bool, links: [RPMILinkStatus],
        dialHz: Int? = nil, answers: [Int]? = nil, scanning: [Int]? = nil, beaconing: Int? = nil
    ) {
        self.listening = listening
        self.callsigns = callsigns
        self.busy = busy
        self.links = links
        self.dialHz = dialHz
        self.answers = answers
        self.scanning = scanning
        self.beaconing = beaconing
    }
}

// MARK: - Beacons and the stations heard (RP-4 §4.4)

/// One beacon to send: a frame with a callsign, addressed to nobody.
public struct RPMIBeacon: Sendable, Hashable {
    /// How long a beacon may be asked to wait for a clear channel, in seconds.
    public static let waits = 1...600

    /// One of the host's callsigns; its first when `nil`.
    public var callsign: String?
    public var ref: RPMIIdentifier?
    /// How long it may wait for a clear channel, in `waits`; 120 when `nil`.
    public var withinSeconds: Int?
    /// The radio's dial, or one of a running scan's.
    public var dialHz: Int?
    /// Where the station is, as much of it as its precision says.
    public var position: RPMIPosition?
    /// `false`: the station's position goes in no form, the modem's own included.
    public var modemPosition: Bool?

    public init(
        as callsign: String? = nil, ref: RPMIIdentifier? = nil, withinSeconds: Int? = nil, dialHz: Int? = nil,
        position: RPMIPosition? = nil, modemPosition: Bool? = nil
    ) {
        self.callsign = callsign
        self.ref = ref
        self.withinSeconds = withinSeconds
        self.dialHz = dialHz
        self.position = position
        self.modemPosition = modemPosition
    }
}

/// A beacon of this host's went, or will not (RP-4 §5 `beacon-sent`).
public struct RPMIBeaconSent: Sendable, Hashable {
    public var ref: RPMIIdentifier?
    public var sent: Bool
    public var dialHz: Int?
    /// Why it will not go.
    public var text: String?
    /// The modem's own words for the mode it went in.
    public var form: String?
    /// Its width on the air, which is not the station's bandwidth.
    public var widthHz: Int?

    public init(
        ref: RPMIIdentifier? = nil, sent: Bool, dialHz: Int? = nil, text: String? = nil, form: String? = nil,
        widthHz: Int? = nil
    ) {
        self.ref = ref
        self.sent = sent
        self.dialHz = dialHz
        self.text = text
        self.form = form
        self.widthHz = widthHz
    }
}

/// A station heard: a `heard` event, or an entry of `stations` (RP-4 §4.4, §5).
public struct RPMIHeard: Sendable, Hashable {
    /// What was heard of it.
    public struct Kind: RawRepresentable, Sendable, Hashable, ExpressibleByStringLiteral {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public init(stringLiteral value: String) {
            self.rawValue = value
        }

        public static let beacon: Kind = "beacon"
        public static let call: Kind = "call"
        public static let answer: Kind = "answer"
        public static let probe: Kind = "probe"
        /// A frame of this host's own link.
        public static let session: Kind = "session"
        public static let datagram: Kind = "datagram"
        /// The station's identification.
        public static let identification: Kind = "id"
    }

    public var callsign: String
    public var snrDB: Double?
    /// The bandwidth the station runs.
    public var bandwidth: Int?
    public var kind: Kind?
    /// Whom a call, an answer or a probe was to.
    public var to: String?
    /// Whether calls to its callsign are answered now, when its beacon says.
    public var answers: Bool?
    /// The radio's dial when it was heard.
    public var dialHz: Int?
    public var position: RPMIPosition?
    /// When, in Unix seconds.
    public var at: Int?
    /// A beacon's own mode and width on the air.
    public var form: String?
    public var widthHz: Int?

    public init(
        callsign: String, snrDB: Double? = nil, bandwidth: Int? = nil, kind: Kind? = nil, to: String? = nil,
        answers: Bool? = nil, dialHz: Int? = nil, position: RPMIPosition? = nil, at: Int? = nil,
        form: String? = nil, widthHz: Int? = nil
    ) {
        self.callsign = callsign
        self.snrDB = snrDB
        self.bandwidth = bandwidth
        self.kind = kind
        self.to = to
        self.answers = answers
        self.dialHz = dialHz
        self.position = position
        self.at = at
        self.form = form
        self.widthHz = widthHz
    }
}
