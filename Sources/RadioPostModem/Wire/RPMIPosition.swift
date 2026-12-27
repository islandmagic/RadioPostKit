// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Where a station is, as a beacon carries it (RP-4 §4.4).
public struct RPMIPosition: Sendable, Hashable {
    /// How much of the position goes: the modem sends as much as this says, never more.
    public enum Precision: String, Sendable, Hashable, CaseIterable {
        /// The 4-character Maidenhead square.
        case grid4
        /// The 6-character Maidenhead square.
        case grid6
        case exact
    }

    public static let latitudes: ClosedRange<Double> = -90...90
    public static let longitudes: ClosedRange<Double> = -180...180

    /// Degrees, north positive.
    public let latitude: Double
    /// Degrees, east positive.
    public let longitude: Double
    public let precision: Precision
    /// The square's locator, in a position heard: the latitude and longitude are then its centre.
    public let grid: String?

    /// `nil` when a coordinate is out of range.
    public init?(latitude: Double, longitude: Double, precision: Precision, grid: String? = nil) {
        guard Self.latitudes.contains(latitude), Self.longitudes.contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        self.precision = precision
        self.grid = grid
    }

    /// The position a JSON object holds: `nil` when a member is missing, of the wrong type or out of
    /// range, or the precision is not one RP-4 names.
    public init?(json: JSONValue) {
        guard let latitude = json["lat"]?.doubleValue, let longitude = json["lon"]?.doubleValue,
              let precision = json["precision"]?.stringValue.flatMap(Precision.init(rawValue:))
        else { return nil }
        self.init(latitude: latitude, longitude: longitude, precision: precision, grid: json["grid"]?.stringValue)
    }

    public var json: JSONValue {
        var members: [String: JSONValue] = [
            "lat": .double(latitude), "lon": .double(longitude), "precision": .string(precision.rawValue),
        ]
        members["grid"] = grid.map(JSONValue.string)
        return .object(members)
    }

    /// What a station hears of this position: itself when `exact`, else its square's centre and
    /// locator.
    var heard: RPMIPosition {
        switch precision {
        case .exact:
            RPMIPosition(latitude: latitude, longitude: longitude, precision: precision) ?? self
        case .grid4, .grid6:
            MaidenheadSquare(latitude: latitude, longitude: longitude, precision: precision).centre ?? self
        }
    }
}

/// The Maidenhead square that holds a position, counted in whole cells from 180° west and 90° south.
private struct MaidenheadSquare {
    /// Subsquares are 5′ of longitude by 2.5′ of latitude.
    private static let subsquaresPerDegreeEast = 12.0
    private static let subsquaresPerDegreeNorth = 24.0
    private static let degreesPerFieldEast = 20
    private static let degreesPerFieldNorth = 10
    private static let degreesPerSquareEast = 2

    private let precision: RPMIPosition.Precision
    private let fieldEast: Int
    private let fieldNorth: Int
    private let squareEast: Int
    private let squareNorth: Int
    private let subsquareEast: Int
    private let subsquareNorth: Int

    init(latitude: Double, longitude: Double, precision: RPMIPosition.Precision) {
        self.precision = precision
        // The antimeridian and the north pole are in the last square, not past it.
        let east = min(longitude - RPMIPosition.longitudes.lowerBound, 360.0.nextDown)
        let north = min(latitude - RPMIPosition.latitudes.lowerBound, 180.0.nextDown)
        let degreesEast = Int(east), degreesNorth = Int(north)
        fieldEast = degreesEast / Self.degreesPerFieldEast
        fieldNorth = degreesNorth / Self.degreesPerFieldNorth
        squareEast = degreesEast % Self.degreesPerFieldEast / Self.degreesPerSquareEast
        squareNorth = degreesNorth % Self.degreesPerFieldNorth
        let withinSquareEast = east.truncatingRemainder(dividingBy: Double(Self.degreesPerSquareEast))
        subsquareEast = Int(withinSquareEast * Self.subsquaresPerDegreeEast)
        subsquareNorth = Int(north.truncatingRemainder(dividingBy: 1) * Self.subsquaresPerDegreeNorth)
    }

    /// The centre is worked in whole 24ths and 48ths of a degree and divided once, so that every
    /// program reading one square gets the same two numbers.
    var centre: RPMIPosition? {
        let west = fieldEast * Self.degreesPerFieldEast + squareEast * Self.degreesPerSquareEast
        let south = fieldNorth * Self.degreesPerFieldNorth + squareNorth
        let east: Double
        let north: Double
        if precision == .grid4 {
            east = Double(west + 1)
            north = Double(south) + 0.5
        } else {
            east = Double(west * 24 + subsquareEast * 2 + 1) / 24
            north = Double(south * 48 + subsquareNorth * 2 + 1) / 48
        }
        return RPMIPosition(
            latitude: RPMIPosition.latitudes.lowerBound + north,
            longitude: RPMIPosition.longitudes.lowerBound + east,
            precision: precision,
            grid: locator
        )
    }

    private var locator: String {
        let square = Self.letter("A", fieldEast) + Self.letter("A", fieldNorth) + "\(squareEast)\(squareNorth)"
        guard precision == .grid6 else { return square }
        return square + Self.letter("a", subsquareEast) + Self.letter("a", subsquareNorth)
    }

    private static func letter(_ first: Unicode.Scalar, _ index: Int) -> String {
        String(Unicode.Scalar(UInt8(first.value) + UInt8(index)))
    }
}
