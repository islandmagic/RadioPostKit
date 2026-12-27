// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

#if canImport(Darwin)
import dnssd
#endif

/// Looks up TXT records through the Darwin system resolver (RP-1 §7.1).
///
/// Pass into ``PostOfficeLookup/init(resolver:)`` on Apple platforms so discovery uses the device
/// DNS path (VPN / private DNS). The default ``PostOfficeLookup`` still uses
/// ``UnavailableDNSResolver`` and does not hit the network. Does not validate DNSSEC; RP-1 §7.1's
/// SHOULD binds only a verifier that does (docs/SPEC_NOTES.md). A host that wants DoH and the
/// resolver's AD flag can inject its own ``DNSTXTResolver``.
///
/// Manual smoke: `PostOfficeLookup(resolver: SystemDNSTXTResolver()).records(for: "radiopost.org")`
/// should see `t=api` / `t=key` when public DNS is available.
public struct SystemDNSTXTResolver: DNSTXTResolver, Sendable {
    public init() {}

    public func txtRecords(for name: String) async throws -> [String] {
        #if canImport(Darwin)
        try await Self.queryTXT(name: name)
        #else
        throw DNSResolverError.unavailable
        #endif
    }
}

/// Decodes one TXT RR's RDATA: RFC 1035 length-prefixed character-strings, concatenated.
enum DNSTXTRdata {
    /// Returns the concatenated character-strings, or `nil` when the RDATA is truncated / invalid.
    static func string(fromRData bytes: [UInt8]) -> String? {
        if bytes.isEmpty { return "" }
        var offset = 0
        var parts: [String] = []
        while offset < bytes.count {
            let length = Int(bytes[offset])
            offset += 1
            guard offset + length <= bytes.count else { return nil }
            let slice = bytes[offset..<(offset + length)]
            parts.append(String(decoding: slice, as: UTF8.self))
            offset += length
        }
        return parts.joined()
    }
}

#if canImport(Darwin)
extension SystemDNSTXTResolver {
    private static func queryTXT(name: String) async throws -> [String] {
        let state = QueryState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String], Error>) in
                state.setContinuation(continuation)

                let context = Unmanaged.passRetained(state).toOpaque()
                var serviceRef: DNSServiceRef?
                let startCode = DNSServiceQueryRecord(
                    &serviceRef,
                    DNSServiceFlags(kDNSServiceFlagsTimeout),
                    0,
                    name,
                    UInt16(kDNSServiceType_TXT),
                    UInt16(kDNSServiceClass_IN),
                    queryCallback,
                    context
                )

                guard startCode == kDNSServiceErr_NoError, let started = serviceRef else {
                    Unmanaged<QueryState>.fromOpaque(context).release()
                    state.finish(throwing: DNSResolverError.queryFailed(code: startCode))
                    return
                }

                if !state.storeServiceRef(started) {
                    DNSServiceRefDeallocate(started)
                    Unmanaged<QueryState>.fromOpaque(context).release()
                    state.finish(throwing: CancellationError())
                    return
                }

                // ProcessResult blocks on the mDNSResponder socket; keep it off the cooperative pool.
                Task.detached(priority: .userInitiated) { [state] in
                    defer {
                        state.deallocateServiceRef()
                        Unmanaged<QueryState>.fromOpaque(context).release()
                    }
                    while !state.isCompleted {
                        guard let ref = state.currentServiceRef() else { break }
                        let processCode = DNSServiceProcessResult(ref)
                        if processCode != kDNSServiceErr_NoError {
                            state.finish(throwing: DNSResolverError.queryFailed(code: processCode))
                            break
                        }
                        if state.isCompleted { break }
                        if !state.isMoreComing {
                            // Answer batch finished without an explicit terminal callback edge case.
                            state.finishWithCollected()
                            break
                        }
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static let queryCallback: DNSServiceQueryRecordReply = {
        _, flags, _, errorCode, _, _, _, rdlen, rdata, _, context in
        guard let context else { return }
        let state = Unmanaged<QueryState>.fromOpaque(context).takeUnretainedValue()
        let moreComing = (flags & DNSServiceFlags(kDNSServiceFlagsMoreComing)) != 0
        state.setMoreComing(moreComing)

        switch Int(errorCode) {
        case kDNSServiceErr_NoError:
            if let rdata, rdlen > 0 {
                let bytes = Array(UnsafeBufferPointer(
                    start: rdata.assumingMemoryBound(to: UInt8.self),
                    count: Int(rdlen)
                ))
                if let text = DNSTXTRdata.string(fromRData: bytes) {
                    state.append(text)
                }
            } else if rdlen == 0 {
                state.append("")
            }
            if !moreComing {
                state.finishWithCollected()
            }
        case kDNSServiceErr_NoSuchRecord, kDNSServiceErr_NoSuchName:
            state.finish(returning: [])
        case kDNSServiceErr_Timeout:
            // Timed out waiting for more: return what was collected (often empty).
            state.finishWithCollected()
        default:
            state.finish(throwing: DNSResolverError.queryFailed(code: errorCode))
        }
    }
}

/// Shared mutable state for one dnssd query; C callbacks and the ProcessResult loop share it.
private final class QueryState: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var moreComing = false
    private var completed = false
    private var cancelled = false
    private var serviceRef: DNSServiceRef?
    private var continuation: CheckedContinuation<[String], Error>?

    var isCompleted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    var isMoreComing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return moreComing
    }

    func setContinuation(_ continuation: CheckedContinuation<[String], Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func setMoreComing(_ value: Bool) {
        lock.lock()
        moreComing = value
        lock.unlock()
    }

    func append(_ text: String) {
        lock.lock()
        texts.append(text)
        lock.unlock()
    }

    /// Returns `false` when the query was already cancelled.
    @discardableResult
    func storeServiceRef(_ ref: DNSServiceRef) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        serviceRef = ref
        return true
    }

    func currentServiceRef() -> DNSServiceRef? {
        lock.lock()
        defer { lock.unlock() }
        return serviceRef
    }

    func finish(returning texts: [String]) {
        resume(returning: texts)
    }

    func finishWithCollected() {
        lock.lock()
        let collected = texts
        lock.unlock()
        resume(returning: collected)
    }

    func finish(throwing error: Error) {
        resume(throwing: error)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let ref = serviceRef
        serviceRef = nil
        let alreadyDone = completed
        lock.unlock()
        if let ref {
            DNSServiceRefDeallocate(ref)
        }
        if !alreadyDone {
            resume(throwing: CancellationError())
        }
    }

    func deallocateServiceRef() {
        lock.lock()
        let ref = serviceRef
        serviceRef = nil
        lock.unlock()
        if let ref {
            DNSServiceRefDeallocate(ref)
        }
    }

    private func resume(returning result: [String]) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }

    private func resume(throwing error: Error) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
#endif
