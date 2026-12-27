// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A gateway's antennas' place (RP-5 §4.4, `site`), on WGS 84.
public struct GatewaySite: Sendable, Hashable {
    /// Degrees, north positive.
    public var latitude: Double
    /// Degrees, east positive.
    public var longitude: Double
    /// Metres above the ground there.
    public var heightAboveGround: Double?

    static let latitudes = -90.0...90.0
    static let longitudes = -180.0...180.0
    static let heights = 0.0...1000.0

    /// `nil` when `lat` or `lon` is missing, of another type or out of its range; a height out of
    /// range is left out alone.
    public init?(_ value: JSONValue) {
        guard let latitude = value["lat"]?.number, Self.latitudes.contains(latitude),
              let longitude = value["lon"]?.number, Self.longitudes.contains(longitude)
        else {
            return nil
        }
        self.latitude = latitude
        self.longitude = longitude
        self.heightAboveGround = value["agl_m"]?.number.flatMap { Self.heights.contains($0) ? $0 : nil }
    }
}

/// The kinds of antenna a record may name (RP-0 §9.6).
public enum AntennaKind: String, Sendable, Hashable, CaseIterable {
    case vertical, dipole, yagi, collinear, loop, nvis, whip, other
    case jPole = "j-pole"
}

/// How a gateway transmits and receives on one channel (RP-5 §4.4, a channel's `station`), for a
/// link budget. Every member is optional; one of another type or out of its range is left out, and
/// so is an antenna this kit does not know.
public struct GatewayStation: Sendable, Hashable {
    public var powerWatts: Double?
    public var antenna: AntennaKind?
    /// Metres above the ground, in place of the site's for this channel.
    public var heightAboveGround: Double?
    /// Over an isotropic antenna.
    public var gainDBi: Double?
    /// Where a directional antenna points, in degrees east of true north; `nil`: all round.
    public var azimuthDegrees: Double?

    static let gains = -30.0...60.0
    static let azimuths = 0.0..<360.0

    /// Reads the `station` of a channel, as `GatewayRecord.channels(knownModems:)` gives it.
    public init(ofChannel channel: JSONValue) {
        let station = channel["station"]
        powerWatts = station?["power_w"]?.number.flatMap { $0 > 0 ? $0 : nil }
        antenna = station?["antenna"]?.string.flatMap(AntennaKind.init(rawValue:))
        heightAboveGround = station?["agl_m"]?.number.flatMap { GatewaySite.heights.contains($0) ? $0 : nil }
        gainDBi = station?["gain_dbi"]?.number.flatMap { Self.gains.contains($0) ? $0 : nil }
        azimuthDegrees = station?["azimuth_deg"]?.number.flatMap { Self.azimuths.contains($0) ? $0 : nil }
    }
}

/// One of the windows in which a gateway listens (RP-5 §4.4, `listens`): it opens `at` seconds after
/// each multiple of `every` since the Unix epoch, for `length` seconds.
public struct ListeningWindow: Sendable, Hashable {
    public var every: UInt64
    public var at: UInt64
    public var length: UInt64

    /// `nil` for a window that does not hold: `length_s` from 1 to `every_s`, `at_s` below it.
    public init?(_ value: JSONValue) {
        guard let every = value["every_s"]?.uint, let at = value["at_s"]?.uint,
              let length = value["length_s"]?.uint,
              every >= 1, at < every, (1...every).contains(length)
        else {
            return nil
        }
        self.every = every
        self.at = at
        self.length = length
    }

    /// Seconds since it last opened. `every` came from an `Int64`, so the sum does not overflow.
    private func phase(at now: UInt64) -> UInt64 {
        (now % every + (every - at)) % every
    }

    /// When the window open at `now` closes; `nil` when it is closed.
    func closes(after now: UInt64) -> UInt64? {
        let phase = phase(at: now)
        guard phase < length else { return nil }
        let (end, overflow) = now.addingReportingOverflow(length - phase)
        return overflow ? .max : end
    }

    /// When it next opens after `now`.
    func opens(after now: UInt64) -> UInt64 {
        let (start, overflow) = now.addingReportingOverflow(every - phase(at: now))
        return overflow ? .max : start
    }
}

/// Whether a gateway listens at a moment, and when that changes (RP-5 §4.4).
public struct ListeningState: Sendable, Hashable {
    public var isOpen: Bool
    /// `nil` when it never changes: no windows, or windows that cover every moment.
    public var changes: UInt64?

    /// How many windows may follow on from one another before they are taken to cover every moment.
    /// The windows come from a list anyone may publish, so the search must end.
    private static let maxFollowingWindows = 64

    /// Windows that follow on, or overlap, are one stretch of listening. No windows: always open.
    init(windows: [ListeningWindow], now: UInt64) {
        guard !windows.isEmpty else {
            self.init(isOpen: true, changes: nil)
            return
        }
        var moment = now
        for _ in 0..<Self.maxFollowingWindows {
            guard let end = windows.compactMap({ $0.closes(after: moment) }).max() else {
                let isOpen = moment > now
                let opens = windows.map { $0.opens(after: now) }.min()
                self.init(isOpen: isOpen, changes: isOpen ? moment : opens)
                return
            }
            moment = end
        }
        self.init(isOpen: true, changes: nil)
    }

    private init(isOpen: Bool, changes: UInt64?) {
        self.isOpen = isOpen
        self.changes = changes
    }
}
