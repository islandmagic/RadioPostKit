// SPDX-License-Identifier: MIT OR Apache-2.0

/// What a modem can do (RP-4 §3, the `caps` of `hello`).
public struct RPMICaps: Sendable, Hashable {
    /// `max_links` when a modem does not say: HF modems carry one link.
    public static let defaultMaxLinks = 1
    /// `max_queue` when a modem does not say.
    public static let defaultMaxQueue = 65_536

    /// Bandwidths in Hz a `connect` may ask for.
    public var bandwidths: [Int]
    /// How many links may be up at once.
    public var maxLinks: Int
    /// `delivered` is reported (§5).
    public var delivery: Bool
    /// Broadcasts are carried (§6).
    public var broadcast: Bool
    /// `quality` is reported (§5).
    public var quality: Bool
    /// `busy` is reported (§5).
    public var busy: Bool
    /// The modem checks the band rules before every transmission (§8).
    public var regulatory: Bool
    /// The most bytes the host should have queued on a link at once.
    public var maxQueue: Int
    /// Other programs may use the modem at the same time, under §1.1's rules.
    public var shared: Bool
    /// The adapter reads and sets the radio's dial (§4.1).
    public var dial: Bool
    /// The adapter scans the radio over a list of dials (§4.2).
    public var scan: Bool
    /// The adapter keeps a call going as long as `connect`'s `call_s` asks (§4).
    public var callSeconds: Bool
    /// The adapter keys a tuner tone (§4.3).
    public var tone: Bool
    /// The most digipeaters a `connect` may go through (§4); 0 when calls go direct only.
    public var via: Int
    /// The adapter says when a call may be arriving, before it is answered (§5).
    public var arriving: Bool
    /// The adapter reports the stations the modem hears and answers `stations` (§4.4).
    public var heard: Bool
    /// The adapter sends beacons (§4.4).
    public var beacon: Bool
    /// A beacon may carry the station's position, and a station heard may say where it is (§4.4).
    public var position: Bool

    public init(
        bandwidths: [Int] = [],
        maxLinks: Int = RPMICaps.defaultMaxLinks,
        delivery: Bool = false,
        broadcast: Bool = false,
        quality: Bool = false,
        busy: Bool = false,
        regulatory: Bool = false,
        maxQueue: Int = RPMICaps.defaultMaxQueue,
        shared: Bool = false,
        dial: Bool = false,
        scan: Bool = false,
        callSeconds: Bool = false,
        tone: Bool = false,
        via: Int = 0,
        arriving: Bool = false,
        heard: Bool = false,
        beacon: Bool = false,
        position: Bool = false
    ) {
        self.bandwidths = bandwidths
        self.maxLinks = maxLinks
        self.delivery = delivery
        self.broadcast = broadcast
        self.quality = quality
        self.busy = busy
        self.regulatory = regulatory
        self.maxQueue = maxQueue
        self.shared = shared
        self.dial = dial
        self.scan = scan
        self.callSeconds = callSeconds
        self.tone = tone
        self.via = via
        self.arriving = arriving
        self.heard = heard
        self.beacon = beacon
        self.position = position
    }

    /// The caps a `hello` answer holds. A member that is absent is false, as §3 says of `shared`
    /// and the members after it, and `via` 0; a member of the wrong type reads as absent, because a
    /// host ignores what it does not understand (§2).
    public init(json: JSONValue?) {
        func flag(_ name: String) -> Bool {
            json?[name]?.boolValue ?? false
        }
        self.init(
            bandwidths: json?["bandwidths"]?.arrayValue?.compactMap(\.intValue) ?? [],
            maxLinks: json?["max_links"]?.intValue ?? Self.defaultMaxLinks,
            delivery: flag("delivery"),
            broadcast: flag("broadcast"),
            quality: flag("quality"),
            busy: flag("busy"),
            regulatory: flag("regulatory"),
            maxQueue: json?["max_queue"]?.intValue ?? Self.defaultMaxQueue,
            shared: flag("shared"),
            dial: flag("dial"),
            scan: flag("scan"),
            callSeconds: flag("call_s"),
            tone: flag("tone"),
            via: max(0, json?["via"]?.intValue ?? 0),
            arriving: flag("arriving"),
            heard: flag("heard"),
            beacon: flag("beacon"),
            position: flag("position")
        )
    }

    /// The `caps` member of `hello`: `shared` always, and `dial` and the members after it only when
    /// the adapter has them, as the reference writes it.
    public var json: JSONValue {
        var members: [String: JSONValue] = [
            "bandwidths": .integers(bandwidths),
            "max_links": .integer(maxLinks),
            "delivery": .bool(delivery),
            "broadcast": .bool(broadcast),
            "quality": .bool(quality),
            "busy": .bool(busy),
            "regulatory": .bool(regulatory),
            "max_queue": .integer(maxQueue),
            "shared": .bool(shared),
        ]
        if dial { members["dial"] = .bool(true) }
        if scan { members["scan"] = .bool(true) }
        if callSeconds { members["call_s"] = .bool(true) }
        if tone { members["tone"] = .bool(true) }
        if via > 0 { members["via"] = .integer(via) }
        if arriving { members["arriving"] = .bool(true) }
        if heard { members["heard"] = .bool(true) }
        if beacon { members["beacon"] = .bool(true) }
        if position { members["position"] = .bool(true) }
        return .object(members)
    }
}
