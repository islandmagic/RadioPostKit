// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// RP-3 §2: PDU framing and the buffer that splits a byte stream into frames.
public enum Framing {
    /// RP-3 §2: a frame starts with two bytes of length, big-endian.
    public static let lengthByteCount = 2
    /// RP-3 §2: every station accepts PDUs of at least this many bytes, and sends no more than
    /// this until it knows the other's `max_pdu`.
    public static let minimumMaxPDU = 1024
    /// RP-3 §2: the largest length a frame can carry.
    public static let largestPDU = 65535

    /// RP-3 §2: two bytes of length, big-endian, then the PDU's deterministic encoding.
    ///
    /// - Throws: `too-large` for a PDU over 65 535 bytes; `malformed` for one with no bytes.
    public static func frame(_ pdu: PDU) throws(ErrorCode) -> Data {
        let encoded = pdu.encoded
        guard !encoded.isEmpty else { throw .malformed }
        guard encoded.count <= largestPDU else { throw .tooLarge }
        var framed = Data([UInt8(encoded.count >> 8), UInt8(encoded.count & 0xFF)])
        framed.append(encoded)
        return framed
    }

    /// RP-3 §2: one whole frame back to its PDU.
    ///
    /// - Throws: `malformed` for a length that is zero or not the frame's, bytes that are not
    ///   deterministic CBOR, or a PDU of no known type.
    public static func unframe(_ data: Data) throws(ErrorCode) -> PDU {
        let bytes = Data(data)
        guard bytes.count >= lengthByteCount else { throw .malformed }
        let length = Int(bytes[bytes.startIndex]) << 8 | Int(bytes[bytes.startIndex + 1])
        guard length > 0, bytes.count == lengthByteCount + length else { throw .malformed }
        return try PDU(decoding: Data(bytes.dropFirst(lengthByteCount)))
    }

    /// The frames of several PDUs, one after another: a transmission's bytes.
    static func transmission(_ pdus: [PDU]) -> Data {
        var bytes = Data()
        for pdu in pdus {
            // Every PDU an engine builds is far below 65 535 bytes.
            if let framed = try? frame(pdu) {
                bytes.append(framed)
            }
        }
        return bytes
    }
}

/// Splits a byte stream into frames as it arrives (RP-3 §2): bytes go in, whole PDUs come out.
public struct Deframer: Sendable {
    private var pending = Data()

    public init() {}

    public mutating func push(_ bytes: Data) {
        pending.append(bytes)
    }

    /// The next whole frame's PDU, if one has arrived.
    ///
    /// A frame over `maxPDU` is `too-large`, known from its length before the PDU arrives;
    /// a frame that is not a PDU is `malformed`. The stream cannot be trusted past either.
    public mutating func next(maxPDU: Int) -> Result<PDU, ErrorCode>? {
        guard pending.count >= Framing.lengthByteCount else { return nil }
        let length = Int(pending[pending.startIndex]) << 8 | Int(pending[pending.startIndex + 1])
        guard length <= maxPDU else { return .failure(.tooLarge) }
        let frameByteCount = Framing.lengthByteCount + length
        guard pending.count >= frameByteCount else { return nil }
        let frame = Data(pending.prefix(frameByteCount))
        pending = Data(pending.dropFirst(frameByteCount))
        do {
            return .success(try Framing.unframe(frame))
        } catch {
            return .failure(error)
        }
    }

    /// Bytes held that do not yet make a whole frame.
    public var heldByteCount: Int {
        pending.count
    }
}

// MARK: - Messages in pieces

/// What a `MSG` completed: the message and its serial, or the message that failed and why.
enum TakenMessage {
    case complete(serial: UInt64?, message: Message, air: Data)
    case failed(id: ContentID, code: ErrorCode)
}

/// Messages arriving in pieces, joined (RP-3 §5.4, §7).
struct InboundMessages: Sendable {
    private var pieces: [ContentID: Partial] = [:]

    init(resuming partials: [Partial] = []) {
        for partial in partials {
            pieces[partial.id] = partial
        }
    }

    /// Takes a `MSG`: the whole message once its last piece is in, or why it failed. Nil while
    /// pieces are still to come.
    mutating func take(_ pdu: PDU) -> TakenMessage? {
        guard let id = pdu.data(MsgKey.id).flatMap({ ContentID(bytes: $0) }) else { return nil }
        guard let offset = pdu.uint(MsgKey.offset),
              let total = pdu.uint(MsgKey.total),
              let data = pdu.data(MsgKey.data)
        else {
            return .failed(id: id, code: .malformed)
        }
        let serial = pdu.uint(MsgKey.serial)
        var entry = pieces[id] ?? Partial(id: id, held: Data(), total: total, serial: serial)
        // Held to its end or past it, so asked for from there: the sender takes that offset as
        // 0 and sends the whole message, which starts it over (RP-3 §7).
        if offset == 0, !entry.held.isEmpty, UInt64(entry.held.count) >= entry.total {
            entry.held = Data()
            entry.total = total
        }
        // RP-3 §5.4, §7: in order and without gaps, from the same air form.
        guard entry.total == total, offset == UInt64(entry.held.count) else {
            pieces[id] = nil
            return .failed(id: id, code: .malformed)
        }
        entry.held.append(data)
        guard UInt64(entry.held.count) >= total else {
            pieces[id] = entry
            return nil
        }
        pieces[id] = nil
        guard UInt64(entry.held.count) == total,
              let message = try? AirForm.decode(entry.held),
              message.contentID == id
        else {
            return .failed(id: id, code: .malformed)
        }
        return .complete(serial: entry.serial ?? serial, message: message, air: entry.held)
    }

    /// What is held when the link breaks, by content ID.
    func held() -> [Partial] {
        pieces.values
            .filter { !$0.held.isEmpty }
            .sorted { $0.id.bytes.lexicographicallyPrecedes($1.id.bytes) }
    }
}

// MARK: - Sending pieces

enum Pieces {
    /// What a `MSG` carries besides its data, with room to spare (RP-3 §2).
    static let overheadByteCount = 64

    /// The most data a `MSG` piece may carry for a peer that takes PDUs of `maxPDU` bytes.
    static func size(maxPDU: UInt64, wanted: Int) -> Int {
        let room = Int(clamping: maxPDU) - overheadByteCount
        return max(min(wanted, room), 1)
    }

    /// The `MSG` PDUs that carry an air form from `offset`, `piece` data bytes at most each.
    /// An offset at or past the air form's end is taken as 0, so the whole message goes (RP-3 §7).
    static func msgPDUs(_ outgoing: OutgoingMessage, offset: UInt64, piece: Int, serial: UInt64?) -> [PDU] {
        let air = outgoing.air
        let start: Int = {
            let asInt = Int(clamping: offset)
            return asInt < air.count ? asInt : 0
        }()
        let step = max(piece, 1)
        return stride(from: start, to: air.count, by: step).map { position in
            let end = min(position + step, air.count)
            let chunk = Data(air[(air.startIndex + position)..<(air.startIndex + end)])
            return PDU.msg(
                id: outgoing.id, offset: UInt64(position), total: UInt64(air.count),
                data: chunk, serial: serial
            )
        }
    }
}

// MARK: - Receipts

/// RP-3 §5.5: what the next `RECEIPT` lists.
struct PendingReceipts: Sendable {
    var complete: [ContentID] = []
    var failed: [Decline] = []

    var isEmpty: Bool {
        complete.isEmpty && failed.isEmpty
    }

    /// The `RECEIPT`, if there is anything to say; the list starts again.
    mutating func takePDU() -> PDU? {
        guard !isEmpty else { return nil }
        let receipt = PDU.receipt(complete: complete, failed: failed)
        self = PendingReceipts()
        return receipt
    }
}

extension ErrorCode {
    /// An error code from the wire; a code the kit does not know is `internal`.
    init(wire code: UInt64) {
        self = ErrorCode(rawValue: code) ?? .internal
    }
}
