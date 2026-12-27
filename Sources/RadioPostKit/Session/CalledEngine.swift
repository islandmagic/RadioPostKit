// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The messages the answering client's user addressed to an account, each with a serial of its
/// own (RP-3 §10).
public typealias MailForAccount = @Sendable (_ address: String) -> [(serial: UInt64, message: OutgoingMessage)]

/// What a client brings to answering a call (RP-3 §10). Nothing in it is read from the clock or
/// the random number generator.
public struct CalledConfig: Sendable {
    /// Its credential (RP-1 §4).
    public var credential: Credential
    /// Signs its statement as the station called (RP-1 §6.5) with its device key.
    public var signer: any Signer
    /// Its clock (RP-0 §4.4).
    public var time: UInt64
    /// A random session ID (`WELCOME` key 2, 8 bytes).
    public var sessionID: Data
    /// A random challenge, used if the caller's statement must be signed again (RP-3 §5.3, 16 bytes).
    public var challenge: Data
    /// The post office keys it holds, to check the caller offline (RP-1 §5).
    public var trust: StationTrust
    /// The (address, nonce) pairs seen in the last 20 minutes (RP-1 §6.3).
    public var seen: [(address: String, nonce: Data)]
    /// What it accepts.
    public var caps: Caps
    /// The most data bytes it puts in one `MSG`, below what the caller accepts.
    public var piece: Int
    /// The mail its user addressed to an account.
    public var mailFor: MailForAccount
    /// Checks the caller's credential and signature (RP-1 §5, §6.3).
    public var verifier: any SignatureVerifier

    public init(
        credential: Credential,
        signer: any Signer,
        time: UInt64,
        sessionID: Data,
        challenge: Data,
        trust: StationTrust,
        seen: [(address: String, nonce: Data)] = [],
        caps: Caps = Caps(),
        piece: Int = Framing.minimumMaxPDU,
        mailFor: @escaping MailForAccount = { _ in [] },
        verifier: any SignatureVerifier = Ed25519.Verifier()
    ) {
        self.credential = credential
        self.signer = signer
        self.time = time
        self.sessionID = sessionID
        self.challenge = challenge
        self.trust = trust
        self.seen = seen
        self.caps = caps
        self.piece = piece
        self.mailFor = mailFor
        self.verifier = verifier
    }
}

/// RP-3 §10: the side of a station-to-station session that was called, a client answering a call.
///
/// A sans-IO engine, like `CallerEngine`: bytes in through `receive`, bytes out through `transmit`.
public struct CalledEngine: Sendable {
    private enum State {
        case hello, challenged, exchange, over
    }

    private let config: CalledConfig
    private let me: Credential.Body
    private var stream = Deframer()
    private var inbound = InboundMessages()
    private var state = State.hello
    private var hello: PDU?
    private var caller: Credential.Body?
    private var acceptedStatement: (address: String, nonce: Data)?
    /// The caller's `HELLO` nonce when its statement was taken in challenge form (RP-1 §6.4).
    private var callerNonce: Data?
    private var waiting: [(serial: UInt64, message: OutgoingMessage)] = []
    private var sent: Set<UInt64> = []
    private var callerCaps = Caps()
    private var receipts = PendingReceipts()
    private var events: [SessionEvent] = []
    private var queued: [Data] = []
    private var ownProof: SessionProof?
    private var callerProof: SessionProof?

    public init(config: CalledConfig) {
        self.config = config
        self.me = config.credential.body
    }

    /// The caller's credential body, once checked.
    public var callerBody: Credential.Body? {
        caller
    }

    /// The (address, nonce) of the caller's statement, once accepted in time form: what the
    /// program adds to the replay cache it gives the next session's `seen` (RP-1 §6.3).
    public var seen: (address: String, nonce: Data)? {
        acceptedStatement
    }

    /// Both stations' proofs, once the caller's statement is accepted and this station's own made
    /// (RP-1 §6.5): what a station-to-station session is reported with (RP-5 §6.6). When the
    /// caller's statement is in challenge form, `nonce` is its `HELLO` nonce (RP-1 §6.4).
    public var proofs: SessionProofs? {
        guard let ownProof, let callerProof else { return nil }
        return SessionProofs(
            started: config.time, mine: ownProof, theirs: callerProof, nonce: callerNonce
        )
    }

    public var isOver: Bool {
        state == .over
    }

    // MARK: - Driving

    /// Bytes the link delivered, in any pieces. Returns what happened.
    public mutating func receive(_ bytes: Data) -> [SessionEvent] {
        stream.push(bytes)
        let maxPDU = Int(clamping: config.caps.maxPDU)
        receiving: while state != .over {
            guard let next = stream.next(maxPDU: maxPDU) else { break receiving }
            switch next {
            case .success(let pdu): handle(pdu)
            case .failure(let code): fail(code)
            }
        }
        return takeEvents()
    }

    /// The next transmission to write to the link, when one is due.
    public mutating func transmit() -> Data? {
        queued.isEmpty ? nil : queued.removeFirst()
    }

    /// The caller hung up, or the link broke: what was received in part.
    public mutating func linkClosed() -> [SessionEvent] {
        events.append(contentsOf: inbound.held().map(SessionEvent.held))
        inbound = InboundMessages()
        state = .over
        events.append(.end)
        return takeEvents()
    }

    private mutating func takeEvents() -> [SessionEvent] {
        defer { events = [] }
        return events
    }

    private mutating func fail(_ code: ErrorCode) {
        queued.append(Framing.transmission([PDU.error(code: code)]))
        events.append(.refused(code))
        state = .over
        events.append(.end)
    }

    // MARK: - Taking PDUs

    private mutating func handle(_ pdu: PDU) {
        switch (state, pdu.type) {
        case (.hello, .hello):
            takeHello(pdu)
        case (.challenged, .auth):
            check(signature: pdu.data(SingleKey.value), challenge: config.challenge)
        case (.hello, .credential):
            takeCredential(pdu)
        case (.exchange, .msg):
            takeMessage(pdu)
        case (.exchange, .receipt):
            takeReceipt(pdu)
        case (.exchange, .request):
            answer(asked: (pdu[RequestKey.send]?.arrayValue ?? []).compactMap(\.uint))
        case (.exchange, .done):
            answer(asked: [])
        case (_, .error):
            events.append(.error(
                code: ErrorCode(wire: pdu.uint(ErrorKey.code) ?? 0),
                text: pdu.text(ErrorKey.text)
            ))
        default:
            fail(.malformed)
        }
    }

    private mutating func takeHello(_ pdu: PDU) {
        let versions = pdu[HelloKey.versions]?.arrayValue?.compactMap(\.uint) ?? []
        guard versions.count == 2, versions[0] <= SessionVersion.current, SessionVersion.current <= versions[1] else {
            return fail(.unsupportedVersion)
        }
        guard pdu.uint(HelloKey.role) == HelloFields.Role.client.rawValue else {
            // A client takes no forwarding (RP-7 §2).
            return fail(.refusedByPolicy)
        }
        callerCaps = Caps(cbor: pdu[HelloKey.caps])
        hello = pdu
        guard pdu[HelloKey.credential] != nil else {
            // It holds no one's credential: ask for it (RP-3 §5.8).
            queued.append(Framing.transmission([notReadyWelcome(status: .credential)]))
            return
        }
        check(signature: pdu.data(HelloKey.signature), challenge: nil)
    }

    private mutating func takeCredential(_ pdu: PDU) {
        guard let hello, let credential = pdu[SingleKey.value] else {
            return fail(.malformed)
        }
        let withCredential = hello
            .setting(HelloKey.credentialHash, to: nil)
            .setting(HelloKey.credential, to: credential)
        self.hello = withCredential
        check(signature: withCredential.data(HelloKey.signature), challenge: nil)
    }

    private mutating func takeMessage(_ pdu: PDU) {
        switch inbound.take(pdu) {
        case .complete(_, let message, let air)?:
            guard message.isAddressed(to: me.address) else {
                // Not for this account: refused and dropped (RP-3 §10, RP-0 §6.2).
                let id = message.contentID
                receipts.failed.append(Decline(id: id, code: .refusedByPolicy))
                events.append(.failed(id: id, code: .refusedByPolicy))
                return
            }
            receipts.complete.append(message.contentID)
            events.append(.received(serial: nil, message: message, air: air))
        case .failed(let id, let code)?:
            receipts.failed.append(Decline(id: id, code: code))
            events.append(.failed(id: id, code: code))
        case nil:
            break
        }
    }

    private mutating func takeReceipt(_ pdu: PDU) {
        for id in pdu.contentIDs(ReceiptKey.complete) {
            events.append(.delivered(id))
        }
    }

    // MARK: - Checking the caller

    private enum Offers {
        /// The content IDs of the offers, in order (RP-1 §6.1).
        static func ids(in hello: PDU) -> [ContentID] {
            (hello[HelloKey.offers]?.arrayValue ?? []).compactMap { Offer(cbor: $0)?.id }
        }
    }

    /// The caller's credential and statement, as a gateway checks them offline (RP-1 §5, §6.3).
    private mutating func check(signature: Data?, challenge: Data?) {
        guard let hello else { return fail(.malformed) }
        guard let credentialBytes = hello.data(HelloKey.credential) else {
            return fail(.credentialRequired)
        }
        guard let credential = Credential(bytes: credentialBytes) else {
            return fail(.credentialInvalid)
        }
        waiting = config.mailFor(credential.body.address)
        let offers = Offers.ids(in: hello)
        var need = CredentialFlags()
        if !offers.isEmpty { need.insert(.send) }
        if !waiting.isEmpty { need.insert(.receive) }
        if let code = credential.verify(
            postOffices: config.trust.postOffices, revocations: config.trust.revocations,
            now: config.time, need: need, verifier: config.verifier
        ) {
            return fail(code)
        }
        guard let statement = callerStatement(hello, offers: offers, challenge: challenge) else {
            return fail(.malformed)
        }
        let verdict = verdict(statement, signature: signature, body: credential.body, challenge: challenge)
        switch verdict {
        case nil:
            accept(statement, signature: signature ?? Data(), credential: credential, hello: hello)
        case .timeSkew? where challenge == nil:
            // Its clock is out, or it did not sign: ask it to sign a challenge (RP-3 §5.3).
            state = .challenged
            queued.append(Framing.transmission([notReadyWelcome(status: .sign, challenge: config.challenge)]))
        case let code?:
            fail(code)
        }
    }

    private func callerStatement(_ hello: PDU, offers: [ContentID], challenge: Data?) -> SessionStatement? {
        let address = hello.text(HelloKey.address) ?? ""
        let operatorCallsign = hello.text(HelloKey.operatorCallsign) ?? ""
        let gateway = hello.text(HelloKey.gateway) ?? ""
        let messages = offers.map(\.bytes)
        if let challenge {
            return SessionStatement(
                address: address, operatorCallsign: operatorCallsign, gateway: gateway,
                messages: messages, challenge: challenge
            )
        }
        guard let nonce = hello.data(HelloKey.nonce), let time = hello.uint(HelloKey.time) else {
            return nil
        }
        return SessionStatement(
            address: address, operatorCallsign: operatorCallsign, gateway: gateway,
            messages: messages, time: time, nonce: nonce
        )
    }

    /// RP-1 §6.3: no signature at all is a clock problem, answered with a challenge.
    private func verdict(
        _ statement: SessionStatement,
        signature: Data?,
        body: Credential.Body,
        challenge: Data?
    ) -> ErrorCode? {
        guard let signature else { return .timeSkew }
        return statement.verify(
            signature: signature, credentialBody: body, me: me.operatorCallsign, now: config.time,
            challenge: challenge, seen: config.seen, verifierRole: .client, verifier: config.verifier
        )
    }

    private mutating func accept(
        _ statement: SessionStatement,
        signature: Data,
        credential: Credential,
        hello: PDU
    ) {
        if statement.challenge == nil, let nonce = statement.nonce {
            acceptedStatement = (statement.address, nonce)
        } else if statement.challenge != nil {
            callerNonce = hello.data(HelloKey.nonce)
        }
        callerProof = SessionProof(
            statement: statement.encoded, signature: signature, credential: credential.bytes
        )
        events.append(.stationProved(credential.body))
        caller = credential.body
        sendReadyWelcome(to: hello)
    }

    // MARK: - WELCOME

    /// A `WELCOME` that is not `ready`: `sign` or `credential` (RP-3 §5.2).
    private func notReadyWelcome(status: WelcomeFields.Status, challenge: Data? = nil) -> PDU {
        PDU.welcome(WelcomeFields(
            session: config.sessionID, status: status, challenge: challenge,
            time: config.time, online: false, cached: false
        ))
    }

    /// `WELCOME` with the proof of this station (RP-1 §6.5), then what goes unasked (RP-3 §5.2).
    private mutating func sendReadyWelcome(to hello: PDU) {
        let entries = waiting.map { WaitingEntry(serial: $0.serial, outgoing: $0.message) }
        let callerOperator = hello.text(HelloKey.operatorCallsign) ?? ""
        // The address as the credential writes it: `WELCOME` carries none, so the caller rebuilds this
        // statement from the credential (RP-1 §6.5; docs/SPEC_NOTES.md).
        let statement = SessionStatement(
            address: me.address, operatorCallsign: me.operatorCallsign, gateway: callerOperator,
            messages: entries.map(\.id.bytes), time: config.time, nonce: hello.data(HelloKey.nonce) ?? Data()
        )
        let signature: Data
        do {
            signature = try Ed25519.sign(context: .session, data: statement.encoded, signer: config.signer)
        } catch {
            return fail(.internal)
        }
        ownProof = SessionProof(
            statement: statement.encoded, signature: signature, credential: config.credential.bytes
        )
        // It cannot tell from an offer whom a message is for, so it takes what it has room for.
        let offers = (hello[HelloKey.offers]?.arrayValue ?? []).compactMap { Offer(cbor: $0) }
        let welcome = PDU.welcome(WelcomeFields(
            session: config.sessionID,
            status: .ready,
            accept: offers.map { PartialReference(id: $0.id, offset: 0) },
            waiting: entries,
            more: 0,
            caps: config.caps,
            time: config.time,
            online: false,
            cached: false,
            credential: config.credential.bytes,
            signature: signature
        ))
        queued.append(Framing.transmission([welcome] + unaskedPDUs(for: hello) + [.done]))
        state = .exchange
    }

    /// Unasked: what fits the caller's `auto`, and the rest of what it holds in part (RP-3 §5.2).
    private mutating func unaskedPDUs(for hello: PDU) -> [PDU] {
        let auto = hello.uint(HelloKey.auto) ?? 0
        let resumable = hello.idPairs(HelloKey.partials)
        let piece = Pieces.size(maxPDU: callerCaps.maxPDU, wanted: config.piece)
        var pdus: [PDU] = []
        for (serial, outgoing) in waiting {
            let resume = resumable.first { $0.id == outgoing.id }?.value
            guard UInt64(outgoing.air.count) <= auto || resume != nil else { continue }
            pdus.append(contentsOf: Pieces.msgPDUs(outgoing, offset: resume ?? 0, piece: piece, serial: serial))
            sent.insert(serial)
        }
        return pdus
    }

    // MARK: - Answering

    /// The caller's turn ended with `DONE` or `REQUEST`: receipts, then what it asked for.
    private mutating func answer(asked: [UInt64]) {
        var pdus: [PDU] = []
        if let receipt = receipts.takePDU() { pdus.append(receipt) }
        if !asked.isEmpty {
            let piece = Pieces.size(maxPDU: callerCaps.maxPDU, wanted: config.piece)
            for (serial, outgoing) in waiting where asked.contains(serial) && !sent.contains(serial) {
                pdus.append(contentsOf: Pieces.msgPDUs(outgoing, offset: 0, piece: piece, serial: serial))
                sent.insert(serial)
            }
            pdus.append(.done)
        }
        if !pdus.isEmpty {
            queued.append(Framing.transmission(pdus))
        }
    }
}
