// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What an applicant's call came to (RP-3 §5.11, §5.12).
public enum ApplicantEvent: Sendable, Hashable {
    /// The gateway answered.
    case applied(RadioApplicationAnswer)
    /// The gateway, or the post office through it, refused.
    case refused(ErrorCode, text: String?)
    /// The gateway answered `malformed`, as one that does not know `APPLY` does (RP-3 §5.11): tell
    /// the user in plain words that it does not take applications.
    case notTaken(text: String?)
    /// What came back is not an answer RP-3 defines.
    case unreadable
    /// The link went before an answer. The application may have reached the post office.
    case broken
}

/// RP-3 §5.11: the applicant's side of a session, a caller with no credential. It sends one `APPLY`
/// in place of `HELLO`, takes one answer, and hangs up.
///
/// A sans-IO engine, like `CallerEngine`.
public struct ApplicantEngine: Sendable {
    /// What the call asks.
    public enum Request: Sendable {
        case new(RadioApplication)
        /// What became of an application made earlier.
        case status(of: ApplicationID)
    }

    /// The largest answer taken. A gateway sends no more than `Framing.minimumMaxPDU`, since an
    /// applicant names no `max_pdu` (RP-3 §2); a longer refusal text does no harm.
    static let maxPDU = 4096

    private let request: Request
    private let gateway: String
    private let callsign: String
    private var stream = Deframer()

    /// Whether the call is done: the caller hangs up (RP-3 §8).
    public private(set) var isOver = false

    /// - Parameters:
    ///   - gateway: The callsign of the station called.
    ///   - callsign: The caller's callsign as on the air.
    public init(request: Request, gateway: String, callsign: String) {
        self.request = request
        self.gateway = gateway
        self.callsign = callsign
    }

    /// The one transmission: `APPLY`, framed.
    ///
    /// - Throws: whatever the signer throws; `too-large` when `APPLY` does not fit a frame.
    public func apply() throws -> Data {
        var fields: [UInt64: CBORValue] = [
            ApplyKey.versions: [.unsigned(SessionVersion.current), .unsigned(SessionVersion.current)],
            ApplyKey.gateway: .text(gateway),
            ApplyKey.callsign: .text(callsign),
        ]
        switch request {
        case .status(let application):
            fields[ApplyKey.application] = .bytes(application.bytes)
        case .new(let application):
            let device = application.signer.publicKey
            let signed = RadioApplication.signedData(
                address: application.address, operatorCallsign: application.operatorCallsign, gateway: gateway
            )
            fields[ApplyKey.address] = .text(application.address)
            fields[ApplyKey.operatorCallsign] = .text(application.operatorCallsign)
            fields[ApplyKey.device] = .bytes(device)
            fields[ApplyKey.signature] = .bytes(
                try Ed25519.sign(context: .applyRadio, data: signed, signer: application.signer)
            )
            switch application.applicant {
            case .named(let name):
                fields[ApplyKey.name] = .text(name)
            case .code(let code):
                fields[ApplyKey.tag] = .bytes(RadioApplication.tag(
                    code: code,
                    device: device,
                    address: application.address,
                    operatorCallsign: application.operatorCallsign
                ))
            }
        }
        return try Framing.frame(PDU(type: .apply, fields: fields))
    }

    /// Bytes the link delivered, in any pieces. Returns what the call came to, once.
    public mutating func receive(_ bytes: Data) -> [ApplicantEvent] {
        guard !isOver else { return [] }
        stream.push(bytes)
        guard let next = stream.next(maxPDU: Self.maxPDU) else { return [] }
        isOver = true
        switch next {
        case .success(let pdu): return [Self.event(for: pdu)]
        case .failure: return [.unreadable]
        }
    }

    /// The link broke, or the gateway hung up.
    public mutating func linkBroken() -> [ApplicantEvent] {
        guard !isOver else { return [] }
        isOver = true
        return [.broken]
    }

    private static func event(for pdu: PDU) -> ApplicantEvent {
        switch pdu.type {
        case .applied:
            return RadioApplicationAnswer(pdu).map(ApplicantEvent.applied) ?? .unreadable
        case .error:
            let code = ErrorCode(wire: pdu.uint(ErrorKey.code) ?? 0)
            let text = pdu.text(ErrorKey.text)
            return code == .malformed ? .notTaken(text: text) : .refused(code, text: text)
        default:
            return .unreadable
        }
    }
}
