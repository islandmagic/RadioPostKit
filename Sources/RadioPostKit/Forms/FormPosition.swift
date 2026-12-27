// SPDX-License-Identifier: MIT OR Apache-2.0

/// A `position` field's value (RP-2 §8.1): WGS 84, in ten-millionths of a degree, north and east
/// positive.
public struct FormPosition: Sendable, Hashable {
    public static let unitsPerDegree: Int64 = 10_000_000
    public static let latitudeRange: ClosedRange<Int64> = -900_000_000...900_000_000
    public static let longitudeRange: ClosedRange<Int64> = -1_800_000_000...1_800_000_000
    private static let decimalPlaces = 7

    public let latitude: Int64
    public let longitude: Int64
    /// How far the true position may be from this one, in metres, when the sender gives it.
    public let distance: UInt64?

    /// `nil` when a coordinate is out of range or the distance is 0 (RP-2 §8.2).
    public init?(latitude: Int64, longitude: Int64, distance: UInt64? = nil) {
        guard Self.latitudeRange.contains(latitude), Self.longitudeRange.contains(longitude), distance != 0 else {
            return nil
        }
        self.latitude = latitude
        self.longitude = longitude
        self.distance = distance
    }

    /// Reads a field's value.
    ///
    /// - Throws: the `FormProblem` RP-2 §8.2 finds in it.
    public init(cbor value: CBORValue) throws(FormProblem) {
        guard let parts = value.arrayValue, parts.count == 2 || parts.count == 3 else { throw .wrongType }
        var integers: [Int64] = []
        for part in parts {
            switch part {
            // Past Int64 is past every range below as well.
            case .unsigned(let number): integers.append(Int64(clamping: number))
            case .negative(let number): integers.append(number)
            default: throw .wrongType
            }
        }
        var distance: UInt64?
        if parts.count == 3 {
            guard let metres = parts[2].uint else { throw .positionOutOfRange }
            distance = metres
        }
        guard let position = Self(latitude: integers[0], longitude: integers[1], distance: distance) else {
            throw .positionOutOfRange
        }
        self = position
    }

    /// The value as a form carries it.
    public var cbor: CBORValue {
        .array([.int(Int(latitude)), .int(Int(longitude))] + (distance.map { [.unsigned($0)] } ?? []))
    }

    /// As RP-2 §8.4 writes it: `33.78123, -84.38765 (EM73ts) ±25 m`.
    public var text: String {
        let place = "\(Self.degrees(latitude)), \(Self.degrees(longitude)) (\(locator))"
        return distance.map { "\(place) \(Self.distanceText(metres: $0))" } ?? place
    }

    /// The 6-character Maidenhead locator, worked out from the integers (RP-2 §8.4).
    public var locator: String {
        let x = min(longitude - Self.longitudeRange.lowerBound, 3_599_999_999)
        let y = min(latitude - Self.latitudeRange.lowerBound, 1_799_999_999)
        return Self.letter(from: "A", x / 200_000_000)
            + Self.letter(from: "A", y / 100_000_000)
            + String(x % 200_000_000 / 20_000_000)
            + String(y % 100_000_000 / 10_000_000)
            + Self.letter(from: "a", x % 20_000_000 * 24 / 20_000_000)
            + Self.letter(from: "a", y % 10_000_000 * 24 / 10_000_000)
    }

    private static func letter(from first: Unicode.Scalar, _ index: Int64) -> String {
        String(Unicode.Scalar(UInt8(first.value) + UInt8(index)))
    }

    /// Seven decimal places, less any trailing zeros but one.
    private static func degrees(_ value: Int64) -> String {
        var text = FormText.decimal(value < 0 ? "-" : "", magnitude: value.magnitude, places: decimalPlaces)
        while text.hasSuffix("0"), !text.hasSuffix(".0") { text.removeLast() }
        return text
    }

    /// Metres under 1000; from there kilometres to a tenth, a `.0` dropped.
    private static func distanceText(metres: UInt64) -> String {
        guard metres >= 1_000 else { return "±\(metres) m" }
        // (metres + 50) ÷ 100, written so that it cannot overflow.
        let tenths = metres / 100 + (metres % 100 + 50) / 100
        return tenths % 10 == 0 ? "±\(tenths / 10) km" : "±\(tenths / 10).\(tenths % 10) km"
    }
}
