// SPDX-License-Identifier: MIT OR Apache-2.0

import Compression
import Foundation

/// A message's air form: one compression byte, then the compressed canonical encoding (RP-2 §4).
public enum AirForm {
    /// The compressions this kit makes and reads (RP-2 §4). Zstandard (2, 3) is not supported.
    public enum Compression: UInt8, Sendable, CaseIterable {
        /// 0: none. MUST be supported.
        case none = 0
        /// 1: raw DEFLATE (RFC 1951), no zlib or gzip header. MUST be supported.
        case deflate = 1
    }

    /// The most a DEFLATE air form may inflate to before refusal as `too-large` (RP-2 §5).
    public static let maxInflatedByteCount = 16 << 20

    private static let streamChunkByteCount = 16 * 1024
    private static let incompressibleSlack = 128

    // MARK: - Encode

    /// Make the air form of a canonical encoding (RP-2 §4). Any valid DEFLATE stream is correct;
    /// the bytes of one are not fixed.
    public static func encode(canonicalEncoding: Data, compression: Compression) -> Data {
        switch compression {
        case .none:
            return Data([compression.rawValue]) + canonicalEncoding
        case .deflate:
            return Data([compression.rawValue]) + deflate(canonicalEncoding)
        }
    }

    /// The smaller of the uncompressed and DEFLATE air forms (RP-2 §4: SHOULD give the fewest bytes).
    public static func smallest(canonicalEncoding: Data) -> Data {
        let candidates = Compression.allCases.map { encode(canonicalEncoding: canonicalEncoding, compression: $0) }
        return candidates.min { $0.count < $1.count }!
    }

    // MARK: - Decode

    /// An air form back to the message it holds. Refuses with `malformed` anything that is not an
    /// air form of a message: an unknown compression byte, a DEFLATE stream that is cut short or has
    /// bytes after its end, or a payload that is not a canonical message; inflates past
    /// `maxInflatedByteCount` as `too-large` (RP-2 §3–§5).
    public static func decode(_ air: Data) throws -> Message {
        let canonical = try canonicalEncoding(of: air)
        return try Message(canonicalEncoding: canonical)
    }

    /// An air form back to its canonical encoding, checked as `decode` does.
    public static func canonicalEncoding(of air: Data) throws -> Data {
        guard let first = air.first else {
            throw MessageError("an empty air form")
        }
        guard let compression = Compression(rawValue: first) else {
            throw MessageError("compression \(first) is not supported")
        }
        let payload = air.dropFirst()
        let canonical: Data
        switch compression {
        case .none:
            canonical = Data(payload)
        case .deflate:
            canonical = try inflate(Data(payload))
        }
        // Decoding refuses non-deterministic CBOR; re-encoding must give the same bytes.
        let message = try Message(canonicalEncoding: canonical)
        guard message.canonicalEncoding == canonical else {
            throw MessageError("not the canonical encoding")
        }
        return canonical
    }

    // MARK: - DEFLATE

    /// Raw DEFLATE: Apple's `COMPRESSION_ZLIB` is RFC 1951 without a header (window bits -15).
    private static func deflate(_ input: Data) -> Data {
        guard !input.isEmpty else { return Data([0x03, 0x00]) } // an empty final fixed block
        let capacity = input.count + input.count / 4 + incompressibleSlack
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                compression_encode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!,
                    capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        precondition(written > 0, "DEFLATE needs more room than its worst case")
        output.removeSubrange(written...)
        return output
    }

    /// Inflate exactly one raw DEFLATE stream (RP-2 §4): refuse a stream that does not end, or
    /// that has bytes after its final block, as `malformed`.
    private static func inflate(_ input: Data) throws -> Data {
        guard let output = try inflatePrefix(input) else {
            throw MessageError("not a complete DEFLATE stream")
        }
        guard try streamByteCount(of: input) == input.count else {
            throw MessageError("bytes after the end of the DEFLATE stream")
        }
        return output
    }

    /// The length of the DEFLATE stream at the start of `input`, which must hold one (RP-2 §4).
    ///
    /// The Compression framework reads all the input it is given and does not say where the stream
    /// ended, so the end is found as the shortest prefix that still inflates completely — the same
    /// answer as refusing bytes after the final block.
    private static func streamByteCount(of input: Data) throws -> Int {
        var shortestFailing = 0
        var longestWorking = input.count
        while longestWorking - shortestFailing > 1 {
            let middle = (shortestFailing + longestWorking) / 2
            if try inflatePrefix(input.prefix(middle)) != nil {
                longestWorking = middle
            } else {
                shortestFailing = middle
            }
        }
        return longestWorking
    }

    /// The inflated bytes when `input` is a whole DEFLATE stream (possibly with bytes after it);
    /// `nil` when it stops before the end of one or is not one.
    private static func inflatePrefix(_ input: Data) throws -> Data? {
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: streamChunkByteCount)
        defer { scratch.deallocate() }

        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK
        else {
            throw MessageError("DEFLATE is unavailable")
        }
        defer { compression_stream_destroy(streamPointer) }

        let contiguous = Data(input)
        return try contiguous.withUnsafeBytes { source -> Data? in
            guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return nil }
            streamPointer.pointee.src_ptr = base
            streamPointer.pointee.src_size = contiguous.count
            return try drain(streamPointer, scratch: scratch)
        }
    }

    private static func drain(
        _ stream: UnsafeMutablePointer<compression_stream>,
        scratch: UnsafeMutablePointer<UInt8>
    ) throws -> Data? {
        var output = Data()
        while true {
            stream.pointee.dst_ptr = scratch
            stream.pointee.dst_size = streamChunkByteCount
            let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            let produced = streamChunkByteCount - stream.pointee.dst_size
            output.append(scratch, count: produced)
            guard output.count <= maxInflatedByteCount else {
                throw MessageError(
                    "inflates to more than \(maxInflatedByteCount) bytes",
                    code: .tooLarge
                )
            }
            switch status {
            case COMPRESSION_STATUS_END:
                return output
            case COMPRESSION_STATUS_OK:
                // No room used and no input left: the stream stops before its end.
                guard produced > 0 || stream.pointee.src_size > 0 else { return nil }
            default:
                return nil
            }
        }
    }
}
