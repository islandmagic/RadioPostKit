// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Which waiting messages to ask for, from those that will not come unasked, by content ID: a
/// local message has no serial (RP-7 §4.4). The engine cannot stop to ask the user mid-turn, so
/// this is the user's standing choice (for example, everything up to some size, or what the user
/// marked in the last listing).
public typealias WaitingChooser = @Sendable ([WaitingEntry]) -> [ContentID]

public enum WaitingChoice {
    /// Ask for none: the listing is all the caller wants.
    public static let nothing: WaitingChooser = { _ in [] }

    /// Ask for every message listed.
    public static let everything: WaitingChooser = { entries in entries.map(\.id) }

    /// Ask for the waiting messages with these serials. A local message (serial 0) is never chosen.
    public static func serials(_ serials: [UInt64]) -> WaitingChooser {
        { entries in
            entries.filter { $0.serial != 0 && serials.contains($0.serial) }.map(\.id)
        }
    }
}

/// What a caller brings to a session (RP-3 §5). Nothing in it is read from the clock, the
/// random number generator or the network: a session can be replayed byte for byte.
public struct CallerConfig: Sendable {
    /// Its credential (RP-1 §4).
    public var credential: Credential
    /// Signs its statements (RP-1 §6.2) with its device key.
    public var signer: any Signer
    /// The callsign of the station it calls.
    public var called: String
    /// Its clock (RP-0 §4.4).
    public var time: UInt64
    /// A random nonce, new for this session (8 bytes).
    public var nonce: Data
    /// Its messages to send, in the order to send them (RP-3 §6.1).
    public var outbox: [OutgoingMessage]
    /// The highest mailbox serial it has picked up (RP-3 §6.2).
    public var cursor: UInt64
    /// Waiting messages up to this many bytes come unasked; 0 lists only.
    public var auto: UInt64
    /// Messages an earlier session left part-received (RP-3 §7).
    public var partials: [Partial]
    /// What it accepts; `renew` asks the gateway for a new credential (RP-3 §5.8).
    public var caps: Caps
    /// Whether the station called holds its credential already, so the hash will do (RP-3 §5.1).
    public var credentialCached: Bool
    /// Whether it signs `HELLO`. A caller that knows its clock is wrong leaves it unsigned and
    /// signs the gateway's challenge instead (RP-3 §5.1).
    public var signsHello: Bool
    /// The most data bytes it puts in one `MSG`, below what the other station accepts.
    public var piece: Int
    /// Calling another client directly (RP-3 §10): the keys to check that station's proof with.
    public var station: StationTrust?
    /// Held attachments to ask for in `REQUEST` (RP-3 §5.6). A call to another station asks for
    /// none: there is no post office.
    public var heldFiles: [HeldFileRequest]
    /// Which waiting messages to ask for.
    public var chooser: WaitingChooser
    /// Checks the other station's signature (RP-1 §6.5). Injected so that tests can count calls.
    public var verifier: any SignatureVerifier

    public init(
        credential: Credential,
        signer: any Signer,
        called: String,
        time: UInt64,
        nonce: Data,
        outbox: [OutgoingMessage] = [],
        cursor: UInt64 = 0,
        auto: UInt64 = 0,
        partials: [Partial] = [],
        caps: Caps = Caps(),
        credentialCached: Bool = false,
        signsHello: Bool = true,
        piece: Int = Framing.minimumMaxPDU,
        station: StationTrust? = nil,
        heldFiles: [HeldFileRequest] = [],
        chooser: @escaping WaitingChooser = WaitingChoice.nothing,
        verifier: any SignatureVerifier = Ed25519.Verifier()
    ) {
        self.credential = credential
        self.signer = signer
        self.called = called
        self.time = time
        self.nonce = nonce
        self.outbox = outbox
        self.cursor = cursor
        self.auto = auto
        self.partials = partials
        self.caps = caps
        self.credentialCached = credentialCached
        self.signsHello = signsHello
        self.piece = piece
        self.station = station
        self.heldFiles = heldFiles
        self.chooser = chooser
        self.verifier = verifier
    }
}

/// RP-3 §5: the caller's side of a session, a client calling a gateway or another client (§10).
///
/// A sans-IO engine: bytes the link delivered go in through `receive`, and the bytes to write to
/// the link come out of `hello` and `transmit`. The program driving it does the rest.
public struct CallerEngine: Sendable {
    /// The `ERROR` text a caller sends a gateway that answered its call for station-to-station
    /// mail (RP-3 §10): the gateway's operator reads why the client left.
    public static let notAStationText =
        "called for station-to-station mail, and a gateway answered: the client hung up"

    private enum State {
        case start, welcome, exchange, over
    }

    /// Where the held attachments' request stands (RP-3 §5.6 `files`).
    private enum FilesAsked {
        case notSent
        /// In a `REQUEST` handed to the link.
        case sent
        /// The gateway's `DONE` came after it.
        case answered
    }

    /// RP-3 §5.2 `WELCOME` `status` values the caller answers.
    private enum Status {
        static let ready: UInt64 = 0
        static let sign: UInt64 = 1
        static let credential: UInt64 = 2
    }

    private var config: CallerConfig
    private let me: Credential.Body
    private var stream = Deframer()
    private var inbound: InboundMessages
    private var state = State.start
    private var waitingReply = false
    private var toSend: [(index: Int, offset: UInt64)]?
    private var peerCaps = Caps()
    private var requests: [UInt64] = []
    /// Local messages asked for by content ID (RP-3 §5.6 `ids`, RP-7 §4.4).
    private var requestedIDs: [ContentID] = []
    private var filesAsked = FilesAsked.notSent
    private var awaitingDone = false
    private var awaitingReceipt: Set<ContentID> = []
    private var sentDone = false
    private var receipts = PendingReceipts()
    private var events: [SessionEvent] = []
    private var queued: [Data] = []
    private var helloProof: SessionProof?
    /// The caller's `HELLO` nonce when its proof is the challenge-form statement (RP-1 §6.4).
    private var challenged: Data?
    private var stationProof: (started: UInt64, proof: SessionProof)?

    public init(config: CallerConfig) {
        self.config = config
        self.me = config.credential.body
        self.inbound = InboundMessages(resuming: config.partials)
    }

    /// Whether the session is over and the caller hangs up (RP-3 §8).
    public var isOver: Bool {
        state == .over
    }

    /// Whether the held attachments were asked for and the gateway answered: its `DONE` came after
    /// the `REQUEST` carrying them. Until then a broken link leaves them to ask for on the next call.
    public var filesAnswered: Bool {
        filesAsked == .answered
    }

    /// Both stations' proofs, once the station called has proved itself (RP-3 §10): what a
    /// station-to-station session is reported with (RP-5 §6.6). When the station called asked for
    /// a challenge, this station's proof is its challenge-form statement, and its `HELLO` nonce
    /// goes with the proofs (RP-1 §6.4).
    public var proofs: SessionProofs? {
        guard let stationProof, let helloProof else { return nil }
        return SessionProofs(
            started: stationProof.started, mine: helloProof, theirs: stationProof.proof,
            nonce: challenged
        )
    }

    // MARK: - Driving

    /// The first transmission: `HELLO`, signed in time form (RP-3 §5.1).
    ///
    /// - Throws: whatever the signer throws; `too-large` when `HELLO` does not fit a frame.
    public mutating func hello() throws -> Data {
        let statement = statement(form: .time(config.time, config.nonce))
        var fields = HelloFields(
            role: .client,
            address: statement.address,
            operatorCallsign: me.operatorCallsign,
            gateway: config.called,
            time: config.time,
            nonce: config.nonce,
            offers: config.outbox.map(\.offer),
            cursor: config.cursor,
            auto: config.auto,
            partials: config.partials.map(\.reference),
            caps: config.caps
        )
        if config.signsHello {
            let signature = try sign(statement)
            fields.signature = signature
            helloProof = SessionProof(
                statement: statement.encoded, signature: signature, credential: config.credential.bytes
            )
        }
        if config.credentialCached {
            fields.credentialHash = config.credential.hash
        } else {
            fields.credential = config.credential.bytes
        }
        let framed = try Framing.frame(PDU.hello(fields))
        state = .welcome
        waitingReply = true
        return framed
    }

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
        if state == .exchange {
            replyWhenDue()
        }
        return takeEvents()
    }

    /// The next transmission to write to the link, when one is due.
    public mutating func transmit() -> Data? {
        queued.isEmpty ? nil : queued.removeFirst()
    }

    /// The link broke (RP-3 §7): what was received in part, to offer under `partials` next time.
    public mutating func linkBroken() -> [SessionEvent] {
        events.append(contentsOf: inbound.held().map(SessionEvent.held))
        inbound = InboundMessages()
        state = .over
        return takeEvents()
    }

    private mutating func takeEvents() -> [SessionEvent] {
        defer { events = [] }
        return events
    }

    // MARK: - Statements

    private enum StatementForm {
        case time(UInt64, Data)
        case challenge(Data)
    }

    private func statement(form: StatementForm) -> SessionStatement {
        let messages = config.outbox.map(\.id.bytes)
        // Signed and sent in lowercase, whatever the credential's capitals (RP-0 §6.2, RP-1 §6.3).
        let address = Address.lowercased(me.address)
        switch form {
        case .time(let time, let nonce):
            return SessionStatement(
                address: address, operatorCallsign: me.operatorCallsign, gateway: config.called,
                messages: messages, time: time, nonce: nonce
            )
        case .challenge(let challenge):
            return SessionStatement(
                address: address, operatorCallsign: me.operatorCallsign, gateway: config.called,
                messages: messages, challenge: challenge
            )
        }
    }

    private func sign(_ statement: SessionStatement) throws -> Data {
        try Ed25519.sign(context: .session, data: statement.encoded, signer: config.signer)
    }

    // MARK: - Ending

    private mutating func end() {
        state = .over
        events.append(.end)
    }

    private mutating func fail(_ code: ErrorCode, saying text: String? = nil) {
        queued.append(Framing.transmission([PDU.error(code: code, text: text)]))
        events.append(.refused(code))
        end()
    }

    // MARK: - Taking PDUs

    private mutating func handle(_ pdu: PDU) {
        switch pdu.type {
        case .welcome where state == .welcome:
            welcome(pdu)
        case .msg where state == .exchange:
            takeMessage(pdu)
        case .receipt:
            takeReceipt(pdu)
        case .done:
            awaitingDone = false
            if filesAsked == .sent {
                filesAsked = .answered
            }
        case .notice:
            events.append(.notice(pdu.text(SingleKey.value) ?? ""))
        case .credential:
            if let credential = pdu.data(SingleKey.value) {
                events.append(.newCredential(credential))
            }
        case .error:
            events.append(.error(
                code: ErrorCode(wire: pdu.uint(ErrorKey.code) ?? 0),
                text: pdu.text(ErrorKey.text)
            ))
            if pdu.bool(ErrorKey.fatal) != false {
                end()
            }
        default:
            fail(.malformed)
        }
    }

    private mutating func takeMessage(_ pdu: PDU) {
        switch inbound.take(pdu) {
        case .complete(let serial, let message, let air)?:
            receipts.complete.append(message.contentID)
            events.append(.received(serial: serial, message: message, air: air))
        case .failed(let id, let code)?:
            receipts.failed.append(Decline(id: id, code: code))
            events.append(.failed(id: id, code: code))
        case nil:
            break
        }
    }

    private mutating func takeReceipt(_ pdu: PDU) {
        for id in pdu.contentIDs(ReceiptKey.complete) {
            awaitingReceipt.remove(id)
            events.append(.delivered(id))
        }
        for (id, _) in pdu.idPairs(ReceiptKey.partial) {
            awaitingReceipt.remove(id)
        }
        for (id, code) in pdu.idPairs(ReceiptKey.failed) {
            awaitingReceipt.remove(id)
            events.append(.notTaken(id: id, code: ErrorCode(wire: code)))
        }
    }

    // MARK: - WELCOME

    private mutating func welcome(_ pdu: PDU) {
        guard pdu.uint(WelcomeKey.version) == SessionVersion.current else {
            return fail(.unsupportedVersion)
        }
        switch pdu.uint(WelcomeKey.status) {
        case Status.sign:
            answerChallenge(pdu)
        case Status.credential:
            queued.append(Framing.transmission([PDU.credential(config.credential.bytes)]))
        case Status.ready:
            ready(pdu)
        default:
            fail(.malformed)
        }
    }

    /// Sign the gateway's challenge (RP-3 §5.3). The caller's proof is then this statement, not
    /// its `HELLO`'s (RP-1 §6.4).
    private mutating func answerChallenge(_ pdu: PDU) {
        guard let challenge = pdu.data(WelcomeKey.challenge), challenge.count == Self.challengeByteCount else {
            return fail(.malformed)
        }
        do {
            let challengeStatement = statement(form: .challenge(challenge))
            let signature = try sign(challengeStatement)
            helloProof = SessionProof(
                statement: challengeStatement.encoded, signature: signature,
                credential: config.credential.bytes
            )
            challenged = config.nonce
            queued.append(Framing.transmission([PDU.auth(signature: signature)]))
        } catch {
            fail(.internal)
        }
    }

    private static let challengeByteCount = 16

    private mutating func ready(_ pdu: PDU) {
        let waiting = (pdu[WelcomeKey.waiting]?.arrayValue ?? []).compactMap(WaitingEntry.init(cbor:))
        var peerAccount: String?
        if let trust = config.station {
            // RP-3 §5.2: keys 13 and 15 are absent from a gateway's WELCOME, and only from it.
            if pdu[WelcomeKey.credential] == nil && pdu[WelcomeKey.signature] == nil {
                events.append(.notAStation)
                return fail(.notAuthorized, saying: Self.notAStationText)
            }
            switch checkStation(pdu, waiting: waiting, trust: trust) {
            case .success(let proved):
                stationProof = (proved.started, proved.proof)
                peerAccount = proved.body.address
                events.append(.stationProved(proved.body))
            case .failure(let code):
                return fail(code)
            }
        }
        peerCaps = Caps(cbor: pdu[WelcomeKey.caps])
        events.append(.welcome(online: pdu.bool(WelcomeKey.online) == true))
        for (id, code) in pdu.idPairs(WelcomeKey.decline) {
            events.append(.notTaken(id: id, code: ErrorCode(wire: code)))
        }
        toSend = outboxToSend(accepted: pdu.idPairs(WelcomeKey.accept), peerAccount: peerAccount)
        chooseRequests(from: waiting)
        events.append(.listed(waiting))
        awaitingDone = true
        state = .exchange
    }

    /// Of the offers taken, what to send and from where; station to station, only the messages for
    /// the account reached (RP-3 §10).
    private func outboxToSend(
        accepted: [(id: ContentID, value: UInt64)],
        peerAccount: String?
    ) -> [(index: Int, offset: UInt64)] {
        config.outbox.enumerated().compactMap { index, outgoing in
            guard let offer = accepted.first(where: { $0.id == outgoing.id }) else { return nil }
            let isForPeer = peerAccount.map { account in
                outgoing.message.isAddressed(to: account)
            } ?? true
            return isForPeer ? (index, offer.value) : nil
        }
    }

    /// What the user asks for, from the waiting messages that will not come unasked (RP-3 §5.2).
    private mutating func chooseRequests(from waiting: [WaitingEntry]) {
        let held = Set(config.partials.map(\.id))
        let notUnasked = waiting.filter { $0.size > config.auto && !held.contains($0.id) }
        let chosen = Set(config.chooser(notUnasked))
        let picked = notUnasked.filter { chosen.contains($0.id) }
        // A local message, listed with serial 0, is asked for by its content ID (RP-7 §4.4).
        requests = picked.filter { !$0.flags.contains(.local) }.map(\.serial)
        requestedIDs = picked.filter { $0.flags.contains(.local) }.map(\.id)
    }

    // MARK: - The called station's proof

    private struct StationProved {
        var body: Credential.Body
        var started: UInt64
        var proof: SessionProof
    }

    /// RP-1 §6.5, RP-3 §10: the station called proves itself before anything is taken from it.
    private func checkStation(
        _ pdu: PDU,
        waiting: [WaitingEntry],
        trust: StationTrust
    ) -> Result<StationProved, ErrorCode> {
        guard let credentialBytes = pdu.data(WelcomeKey.credential),
              let signature = pdu.data(WelcomeKey.signature)
        else {
            return .failure(.notAuthorized)
        }
        guard let time = pdu.uint(WelcomeKey.time) else { return .failure(.malformed) }
        guard let credential = Credential(bytes: credentialBytes) else {
            return .failure(.credentialInvalid)
        }
        var need = CredentialFlags()
        if !waiting.isEmpty { need.insert(.send) }
        if !config.outbox.isEmpty { need.insert(.receive) }
        if let code = credential.verify(
            postOffices: trust.postOffices, revocations: trust.revocations,
            now: config.time, need: need, verifier: config.verifier
        ) {
            return .failure(code)
        }
        let statement = SessionStatement(
            address: credential.body.address,
            operatorCallsign: credential.body.operatorCallsign,
            gateway: me.operatorCallsign,
            messages: waiting.map(\.id.bytes),
            time: time,
            nonce: config.nonce
        )
        if let code = statement.verify(
            signature: signature, credentialBody: credential.body, me: me.operatorCallsign,
            now: config.time, sentNonce: config.nonce, verifierRole: .client, verifier: config.verifier
        ) {
            return .failure(code)
        }
        let proof = SessionProof(statement: statement.encoded, signature: signature, credential: credentialBytes)
        return .success(StationProved(body: credential.body, started: time, proof: proof))
    }

    // MARK: - Answering

    /// Answer once the other station has said all it owes this turn: its `DONE` (after `WELCOME`
    /// or a `REQUEST`) and receipts for everything sent (RP-3 §5.7).
    private mutating func replyWhenDue() {
        guard waitingReply, !awaitingDone, awaitingReceipt.isEmpty else { return }
        var pdus: [PDU] = []
        if let pending = toSend {
            toSend = nil
            pdus.append(contentsOf: firstTurn(sending: pending))
        } else {
            if let receipt = receipts.takePDU() { pdus.append(receipt) }
            if !sentDone {
                pdus.append(.done)
                sentDone = true
            }
        }
        if !pdus.isEmpty {
            queued.append(Framing.transmission(pdus))
        }
        // Over when both have said DONE and every message sent is receipted (RP-3 §8).
        if !awaitingDone && awaitingReceipt.isEmpty {
            end()
        }
    }

    /// The turn after `WELCOME`: its messages, receipts, and then `REQUEST` or `DONE`.
    private mutating func firstTurn(sending pending: [(index: Int, offset: UInt64)]) -> [PDU] {
        var pdus: [PDU] = []
        let piece = Pieces.size(maxPDU: peerCaps.maxPDU, wanted: config.piece)
        for (index, offset) in pending {
            let outgoing = config.outbox[index]
            pdus.append(contentsOf: Pieces.msgPDUs(outgoing, offset: offset, piece: piece, serial: nil))
            awaitingReceipt.insert(outgoing.id)
        }
        if let receipt = receipts.takePDU() { pdus.append(receipt) }
        let askForFiles = config.station == nil && filesAsked == .notSent && !config.heldFiles.isEmpty
        if requests.isEmpty && requestedIDs.isEmpty && !askForFiles {
            pdus.append(.done)
            sentDone = true
        } else {
            pdus.append(.request(
                send: requests,
                files: askForFiles ? config.heldFiles : [],
                ids: requestedIDs
            ))
            if askForFiles { filesAsked = .sent }
            awaitingDone = true
        }
        return pdus
    }
}
