// SPDX-License-Identifier: MIT OR Apache-2.0

/// Numbers the requests on one connection to an adapter, from 1 (RP-4 §2). Sans-IO: it only makes
/// the messages.
public struct RPMIRequestBuilder: Sendable {
    private var nextNumber: Int64

    public init(firstID: Int64 = 1) {
        self.nextNumber = firstID
    }

    /// The `id` the next request that takes one will carry.
    public var nextID: RPMIIdentifier {
        .integer(nextNumber)
    }

    /// The request with its `id`: a `send` has none, as the reference's host writes it (its answers
    /// are `queued` and `delivered`).
    public mutating func message(for request: RPMIRequest) -> RPMIRequestMessage {
        guard request.takesID else { return RPMIRequestMessage(id: nil, request: request) }
        let id = nextID
        nextNumber += 1
        return RPMIRequestMessage(id: id, request: request)
    }

    /// `hello`: the host speaks version 1 only (RP-4 §3).
    public mutating func hello(app: String) -> RPMIRequestMessage {
        message(for: .hello(lowest: RPMIWire.version, highest: RPMIWire.version, app: app))
    }
}
