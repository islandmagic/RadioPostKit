// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// One station's modem and adapter on a loopback channel.
public struct LoopbackConfiguration: Sendable {
    /// How long the simulated modem stays on each dial of a scan (RP-4 §4.2): a modem's own
    /// choice, here a round figure, as the reference has it. A scan's `scan_s` is the dials less
    /// one, times this.
    public static let scanDwellSeconds = 10
    /// How many bytes a `received` carries at most, as the vectors' simulated modem has it.
    public static let defaultFrameBytes = 128
    /// The simulated modem's name in `hello`, as the vectors give it.
    public static let defaultModem = "rpref simulated modem 1"

    public var modem: String
    public var caps: RPMICaps
    /// Link IDs are this adapter's own: this prefix and a count from 1.
    public var linkPrefix: String
    public var frameBytes: Int
    /// The radio's dial at the start, in hertz, with `caps.dial` (RP-4 §4.1).
    public var dialHz: Int?

    public init(
        modem: String = LoopbackConfiguration.defaultModem,
        caps: RPMICaps,
        linkPrefix: String,
        frameBytes: Int = LoopbackConfiguration.defaultFrameBytes,
        dialHz: Int? = nil
    ) {
        self.modem = modem
        self.caps = caps
        self.linkPrefix = linkPrefix
        self.frameBytes = frameBytes
        self.dialHz = dialHz
    }
}

/// What a loopback channel did on a host's connection, in order.
public enum LoopbackLogEntry: Sendable, Hashable {
    case opened(station: String, host: String)
    /// The host's connection closed, whether the host or the adapter closed it.
    case closed(station: String, host: String)
    /// A line from the host, as it came.
    case line(station: String, host: String, text: String)
    /// A request from the host.
    case request(station: String, host: String, message: RPMIMessage)
    /// What the adapter said to the host.
    case event(station: String, host: String, message: RPMIMessage)
}

/// A simulated radio channel: stations on it, each with an adapter that serves the hosts connected
/// to it under RP-4 §1 to §7. This is the loopback adapter: calls, data and broadcasts cross the
/// channel at once and in a fixed order, so a conversation comes out the same every time, as the
/// reference that made `rpmi-conversations.json` has it. Nothing here is about real radios.
///
/// Nothing waits on a clock: a call nobody answers fails `timeout` when the program calls
/// `giveUp()`. `now` only dates the stations heard.
public actor LoopbackChannel {
    private final class HostConnection {
        let name: String
        var hello = false
        var callsigns: [String] = []
        var listening = false
        /// The last `busy` it was told.
        var busy = false
        let sink: AsyncStream<RPMIEvent>.Continuation?

        init(name: String, sink: AsyncStream<RPMIEvent>.Continuation?) {
            self.name = name
            self.sink = sink
        }
    }

    private final class Station {
        let name: String
        let configuration: LoopbackConfiguration
        var dialHz: Int?
        var hosts: [HostConnection] = []
        /// The scan under way (RP-4 §4.2): the host it is for, and its dials, the first the home.
        var scanning: (host: String, dials: [Int])?
        var linkCount = 0
        /// The stations its modem has heard, the most recently heard first, each once (RP-4 §4.4).
        var heard: [RPMIHeard] = []

        init(name: String, configuration: LoopbackConfiguration) {
            self.name = name
            self.configuration = configuration
            self.dialHz = configuration.dialHz
        }

        func host(_ name: String) -> HostConnection? {
            hosts.first { $0.name == name }
        }
    }

    /// One station's end of a link.
    private final class End {
        let station: Station
        let host: String
        let link: String
        let local: String
        let remote: String
        let direction: RPMIDirection
        let bandwidth: Int?
        var peer: End?

        init(station: Station, host: String, link: String, local: String, remote: String, direction: RPMIDirection, bandwidth: Int?) {
            self.station = station
            self.host = host
            self.link = link
            self.local = local
            self.remote = remote
            self.direction = direction
            self.bandwidth = bandwidth
        }
    }

    /// A call placed and not yet answered.
    private final class Call {
        let station: Station
        let host: String
        let id: RPMIIdentifier?
        let local: String
        let remote: String
        let bandwidth: Int?

        init(station: Station, host: String, id: RPMIIdentifier?, local: String, remote: String, bandwidth: Int?) {
            self.station = station
            self.host = host
            self.id = id
            self.local = local
            self.remote = remote
            self.bandwidth = bandwidth
        }
    }

    private var stations: [Station] = []
    private var ends: [End] = []
    private var calls: [Call] = []
    private let keepsLog: Bool
    private let now: @Sendable () -> Int

    /// Everything said on every connection, in order, when the channel keeps a log: what the
    /// conformance replays compare.
    public private(set) var log: [LoopbackLogEntry] = []

    /// A channel. `keepsLog` records every line exchanged, for tests; it grows without bound. `now` is
    /// the time in Unix seconds, for the `at` of a station heard.
    public init(
        keepsLog: Bool = false,
        now: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }
    ) {
        self.keepsLog = keepsLog
        self.now = now
    }

    /// Whether a call is under way that nobody has answered.
    public var hasCalls: Bool {
        !calls.isEmpty
    }

    // MARK: - Stations and connections

    /// Puts a station on the channel. Calls go to the first station that holds the callsign called.
    public func addStation(_ name: String, configuration: LoopbackConfiguration) {
        stations.append(Station(name: name, configuration: configuration))
    }

    /// A host connects to a station's adapter. Nothing is answered until its `hello` (RP-4 §3).
    public func attach(station name: String, host: String) -> LoopbackConnection? {
        guard let station = station(named: name), station.host(host) == nil else { return nil }
        let (events, sink) = AsyncStream.makeStream(of: RPMIEvent.self)
        station.hosts.append(HostConnection(name: host, sink: sink))
        record(.opened(station: name, host: host))
        return LoopbackConnection(channel: self, station: name, host: host, events: events)
    }

    /// A host connection with no event stream: for a test that reads `log`.
    public func open(station name: String, host: String) {
        guard let station = station(named: name), station.host(host) == nil else { return }
        station.hosts.append(HostConnection(name: host, sink: nil))
        record(.opened(station: name, host: host))
    }

    public func isOpen(station name: String, host: String) -> Bool {
        station(named: name)?.host(host) != nil
    }

    /// The host's connection closes: its calls, links and callsigns go with it (RP-4 §1.1).
    public func close(station name: String, host: String) {
        guard let station = station(named: name), let connection = station.host(host) else { return }
        record(.closed(station: name, host: host))
        station.hosts.removeAll { $0 === connection }
        connection.sink?.finish()
        for end in ends.filter({ $0.station === station && $0.host == host }) {
            finish(end, reason: .failure)
        }
        calls.removeAll { $0.station === station && $0.host == host }
        if let scan = station.scanning, scan.host == host, let home = scan.dials.first {
            // its scan ends with it, and the radio goes home (RP-4 §4.2)
            station.scanning = nil
            goTo(home, station: station)
        }
    }

    /// The modems give up on every call nobody answered.
    public func giveUp() {
        let waiting = calls
        calls.removeAll()
        for call in waiting {
            emit(call.station, host: call.host, .failed(
                id: call.id, RPMIFailure(code: .timeout, text: "no answer", heard: false)
            ))
        }
    }

    // MARK: - Requests

    /// A line from a host, as it came: read as RP-4 §2 says, answered with `malformed` when it is
    /// not RPMI.
    public func request(station name: String, host: String, line: String) {
        guard let station = station(named: name), station.host(host) != nil else { return }
        record(.line(station: name, host: host, text: line))
        switch RPMIWire.parse(line: line) {
        case .failure(let rejection): emit(station, host: host, rejection.event)
        case .success(let message): dispatch(station, host: host, message: message)
        }
    }

    /// A request from a host.
    public func request(station name: String, host: String, message: RPMIMessage) {
        guard let station = station(named: name), station.host(host) != nil else { return }
        record(.request(station: name, host: host, message: message))
        dispatch(station, host: host, message: message)
    }

    private func dispatch(_ station: Station, host: String, message: RPMIMessage) {
        guard let connection = station.host(host) else { return }
        switch RPMIWire.admit(message, helloSaid: connection.hello) {
        case .failure(let rejection): emit(station, host: host, rejection.event)
        case .success(let request): handle(request, station: station, connection: connection)
        }
    }

    private func handle(_ message: RPMIRequestMessage, station: Station, connection: HostConnection) {
        let id = message.id
        switch message.request {
        case .hello(let lowest, let highest, _):
            hello(lowest: lowest, highest: highest, id: id, station: station, connection: connection)
        case .callsigns(let callsigns):
            setCallsigns(callsigns, id: id, station: station, connection: connection)
        case .listen(let on):
            listen(on, id: id, station: station, connection: connection)
        case .connect(let remote, let local, let bandwidth, _, let via):
            connect(
                remote: remote, as: local, bandwidth: bandwidth, via: via, id: id, station: station, connection: connection
            )
        case .send(let link, let data, let ref):
            send(data, link: link, ref: ref, id: id, station: station, connection: connection)
        case .disconnect(let link):
            disconnect(link: link, id: id, station: station, connection: connection)
        case .abort(let link):
            abort(link: link, id: id, station: station, connection: connection)
        case .broadcast(let data, let ref, let dialHz):
            broadcast(data, ref: ref, dialHz: dialHz, id: id, station: station, connection: connection)
        case .status:
            status(id: id, station: station, connection: connection)
        case .dial:
            readDial(id: id, station: station, connection: connection)
        case .tune(let dialHz):
            tune(dialHz, id: id, station: station, connection: connection)
        case .scan(let dials, let stay):
            scan(dials, stay: stay, id: id, station: station, connection: connection)
        case .tone(let seconds):
            tone(seconds, id: id, station: station, connection: connection)
        case .stations:
            stations(id: id, station: station, connection: connection)
        case .beacon(let wanted):
            beacon(wanted, id: id, station: station, connection: connection)
        }
    }

    // MARK: - Answering

    private func record(_ entry: LoopbackLogEntry) {
        if keepsLog { log.append(entry) }
    }

    private func station(named name: String) -> Station? {
        stations.first { $0.name == name }
    }

    private func emit(_ station: Station, host: String, _ event: RPMIEvent) {
        guard let connection = station.host(host) else { return }
        record(.event(station: station.name, host: host, message: event.message))
        connection.sink?.yield(event)
    }

    private func answerOK(_ id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        if let id { emit(station, host: connection.name, .ok(id: id)) }
    }

    private func refuse(
        _ code: RPMIErrorCode, _ text: String, id: RPMIIdentifier?, station: Station, connection: HostConnection
    ) {
        emit(station, host: connection.name, .error(id: id, code: code, text: text))
    }

    private func isFull(_ station: Station) -> Bool {
        ends.filter { $0.station === station }.count >= station.configuration.caps.maxLinks
    }

    private func isCalling(_ station: Station, host: String) -> Bool {
        calls.contains { $0.station === station && $0.host == host }
    }

    private func isUp(on station: Station) -> Bool {
        ends.contains { $0.station === station } || calls.contains { $0.station === station }
    }

    private func end(of connection: HostConnection, station: Station, link: String) -> End? {
        ends.first { $0.station === station && $0.host == connection.name && $0.link == link }
    }

    // MARK: - hello, callsigns, listen

    private func hello(
        lowest: Int, highest: Int, id: RPMIIdentifier?, station: Station, connection: HostConnection
    ) {
        guard RPMIWire.speaks(lowest: lowest, highest: highest) else {
            refuse(.unsupportedVersion, "this adapter speaks \(RPMIWire.version)", id: id, station: station, connection: connection)
            close(station: station.name, host: connection.name)
            return
        }
        // RP-4 §1.1, §3: a modem that is not shared serves one host.
        if !station.configuration.caps.shared, station.hosts.contains(where: { $0 !== connection && $0.hello }) {
            refuse(.busy, "another program has this modem", id: id, station: station, connection: connection)
            close(station: station.name, host: connection.name)
            return
        }
        connection.hello = true
        emit(station, host: connection.name, .hello(
            id: id, version: RPMIWire.version, modem: station.configuration.modem, caps: station.configuration.caps
        ))
    }

    private func setCallsigns(_ wanted: [String], id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        for other in station.hosts where other !== connection {
            if let taken = wanted.first(where: other.callsigns.contains) {
                refuse(.claimed, "\(taken) is held by another program", id: id, station: station, connection: connection)
                return
            }
        }
        connection.callsigns = wanted
        answerOK(id, station: station, connection: connection)
    }

    private func listen(_ on: Bool, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard !connection.callsigns.isEmpty else {
            refuse(.refused, "no callsigns yet", id: id, station: station, connection: connection)
            return
        }
        connection.listening = on
        answerOK(id, station: station, connection: connection)
    }

    // MARK: - Calls and links

    private func connect(
        remote: String, as requested: String?, bandwidth: Int?, via: [String], id: RPMIIdentifier?,
        station: Station, connection: HostConnection
    ) {
        guard let first = connection.callsigns.first else {
            refuse(.refused, "no callsigns yet", id: id, station: station, connection: connection)
            return
        }
        let local = requested ?? first
        guard connection.callsigns.contains(local) else {
            refuse(.notAuthorized, "\(local) is not this host's", id: id, station: station, connection: connection)
            return
        }
        if let bandwidth, !station.configuration.caps.bandwidths.contains(bandwidth) {
            refuse(.unsupported, "no \(bandwidth) Hz on this modem", id: id, station: station, connection: connection)
            return
        }
        guard via.count <= station.configuration.caps.via else {
            refuse(.unsupported, "no call through \(via.count) digipeaters", id: id, station: station, connection: connection)
            return
        }
        if isFull(station) || isCalling(station, host: connection.name) || isBusy(station, host: connection.name) {
            refuse(.busy, "a link or a call is up", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
        place(Call(station: station, host: connection.name, id: id, local: local, remote: remote, bandwidth: bandwidth))
    }

    /// A call goes out: the first host anywhere that holds the callsign and listens answers.
    private func place(_ call: Call) {
        for station in stations where station !== call.station && !isFull(station) {
            for host in station.hosts where host.hello && host.listening && host.callsigns.contains(call.remote) {
                answer(call, station: station, host: host)
                return
            }
        }
        calls.append(call)
    }

    private func answer(_ call: Call, station: Station, host: HostConnection) {
        emit(station, host: host.name, .incoming(remote: call.local, local: call.remote))
        let callee = newEnd(station: station, host: host.name, local: call.remote, remote: call.local, direction: .incoming, bandwidth: call.bandwidth)
        let caller = newEnd(station: call.station, host: call.host, local: call.local, remote: call.remote, direction: .outgoing, bandwidth: call.bandwidth)
        callee.peer = caller
        caller.peer = callee
        emit(station, host: host.name, .connected(id: nil, link: link(of: callee)))
        emit(call.station, host: call.host, .connected(id: call.id, link: link(of: caller)))
        updateBusy()
    }

    private func newEnd(
        station: Station, host: String, local: String, remote: String, direction: RPMIDirection, bandwidth: Int?
    ) -> End {
        station.linkCount += 1
        let end = End(
            station: station, host: host, link: "\(station.configuration.linkPrefix)\(station.linkCount)",
            local: local, remote: remote, direction: direction, bandwidth: bandwidth
        )
        ends.append(end)
        return end
    }

    private func link(of end: End) -> RPMILink {
        RPMILink(link: end.link, remote: end.remote, local: end.local, direction: end.direction, bandwidth: end.bandwidth)
    }

    /// A link ends at both stations: this end for `reason`, the other for `remote`.
    private func finish(_ end: End, reason: RPMIDisconnectReason) {
        guard let peer = end.peer else { return }
        for (each, why) in [(end, reason), (peer, RPMIDisconnectReason.remote)] {
            ends.removeAll { $0 === each }
            emit(each.station, host: each.host, .disconnected(link: each.link, reason: why, text: nil))
        }
        updateBusy()
    }

    /// The channel is in use by others: some link with no end at this host (RP-4 §1.1).
    private func isBusy(_ station: Station, host: String) -> Bool {
        let mine = ends.filter { $0.station === station && $0.host == host }
        return ends.contains { end in
            !mine.contains { $0 === end } && !mine.contains { $0 === end.peer }
        }
    }

    private func updateBusy() {
        for station in stations where station.configuration.caps.busy {
            for host in station.hosts {
                let now = isBusy(station, host: host.name)
                if host.hello && now != host.busy {
                    host.busy = now
                    emit(station, host: host.name, .busy(now))
                }
            }
        }
    }

    private func send(
        _ data: Data, link: String, ref: RPMIIdentifier?, id: RPMIIdentifier?, station: Station, connection: HostConnection
    ) {
        guard let end = end(of: connection, station: station, link: link), let peer = end.peer else {
            refuse(.notConnected, "no such link of this host's", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
        emit(station, host: connection.name, .queued(link: link, bytes: data.count))
        let piece = peer.station.configuration.frameBytes
        for start in stride(from: 0, to: data.count, by: piece) {
            let chunk = data.subdata(in: start..<min(start + piece, data.count))
            emit(peer.station, host: peer.host, .received(link: peer.link, data: chunk))
        }
        if let ref, station.configuration.caps.delivery {
            emit(station, host: connection.name, .delivered(link: link, ref: ref))
        }
        emit(station, host: connection.name, .queued(link: link, bytes: 0))
    }

    private func disconnect(link: String, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard let end = end(of: connection, station: station, link: link) else {
            refuse(.notConnected, "no such link of this host's", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
        finish(end, reason: .local)
    }

    private func abort(link: String?, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        if let link {
            disconnect(link: link, id: id, station: station, connection: connection)
            return
        }
        guard let call = calls.first(where: { $0.station === station && $0.host == connection.name }) else {
            refuse(.notConnected, "no call under way", id: id, station: station, connection: connection)
            return
        }
        calls.removeAll { $0 === call }
        answerOK(id, station: station, connection: connection)
        emit(station, host: connection.name, .failed(
            id: call.id, RPMIFailure(code: .aborted, text: "the host aborted")
        ))
    }

    // MARK: - Broadcasts and status

    private func broadcast(
        _ data: Data, ref: RPMIIdentifier?, dialHz: Int?, id: RPMIIdentifier?, station: Station, connection: HostConnection
    ) {
        guard station.configuration.caps.broadcast else {
            refuse(.unsupported, "no broadcasts on this modem", id: id, station: station, connection: connection)
            return
        }
        guard let source = connection.callsigns.first else {
            refuse(.refused, "no callsigns yet", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
        // RP-4 §6: a dial of the running scan is where it goes out; any other, and it goes where the radio is.
        if let dialHz, station.configuration.caps.dial, isScanning(dialHz, station: station) {
            goTo(dialHz, station: station)
        }
        for other in stations where other !== station {
            let heard = RPMIBroadcast(source: source, data: data, dialHz: shownDial(of: other))
            for host in other.hosts where host.hello {
                emit(other, host: host.name, .broadcast(heard))
            }
        }
        emit(station, host: connection.name, .broadcastSent(ref: ref, sent: true, text: nil))
    }

    private func status(id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        let links = ends.filter { $0.station === station && $0.host == connection.name }.map {
            RPMILinkStatus(link: $0.link, remote: $0.remote, direction: $0.direction, queued: 0)
        }
        emit(station, host: connection.name, .status(id: id, RPMIStatus(
            listening: connection.listening, callsigns: connection.callsigns,
            busy: isBusy(station, host: connection.name), links: links,
            dialHz: shownDial(of: station), scanning: station.scanning?.dials
        )))
    }

    // MARK: - The dial, scans and the tone (RP-4 §4.1 to §4.3)

    /// RP-4 §4.1: `dial` reads the radio's dial.
    private func readDial(id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard station.configuration.caps.dial else {
            refuse(.unsupported, "this modem has no dial", id: id, station: station, connection: connection)
            return
        }
        guard let dialHz = station.dialHz else {
            refuse(.refused, "the radio has not said", id: id, station: station, connection: connection)
            return
        }
        emit(station, host: connection.name, .dial(id: id, dialHz: dialHz))
    }

    /// RP-4 §1.1, §4.1: `tune` sets the dial. The dial is the station's, so it moves only while
    /// nothing is up on it, and every host hears where it went.
    private func tune(_ dialHz: Int, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard station.configuration.caps.dial else {
            refuse(.unsupported, "this modem has no dial", id: id, station: station, connection: connection)
            return
        }
        guard !isUp(on: station) else {
            refuse(.busy, "a link or a call is up on the station", id: id, station: station, connection: connection)
            return
        }
        station.dialHz = dialHz
        answerOK(id, station: station, connection: connection)
        if let scan = station.scanning {
            // the operator wins: a tune ends the scan, and the radio stays where it was put
            station.scanning = nil
            let why = scan.host == connection.name ? "asked" : "tuned"
            emit(station, host: scan.host, .scan(id: nil, dials: [], scanSeconds: nil, why: why))
        }
        tellDial(station)
    }

    /// RP-4 §4.2: listen on several dials in turn. One host scans at a time; a list with no dials
    /// stops the host's own scan and sends the radio home, unless told to `stay`; a new list replaces it. The simulated
    /// modem has no clock: it says how long a call must keep trying, and puts the radio on the
    /// first dial when it is on none of them.
    private func scan(_ dials: [Int], stay: Bool, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard station.configuration.caps.scan else {
            refuse(.unsupported, "this modem does not scan", id: id, station: station, connection: connection)
            return
        }
        if let scanning = station.scanning, scanning.host != connection.name {
            refuse(.busy, "another program is scanning this station", id: id, station: station, connection: connection)
            return
        }
        guard let home = dials.first else {
            let homeBefore = station.scanning?.dials.first
            station.scanning = nil
            emit(station, host: connection.name, .scan(id: id, dials: [], scanSeconds: nil, why: nil))
            if let homeBefore, !stay { goTo(homeBefore, station: station) }
            return
        }
        guard Set(dials).count == dials.count else {
            refuse(.refused, "a dial is given twice", id: id, station: station, connection: connection)
            return
        }
        station.scanning = (connection.name, dials)
        let scanSeconds = (dials.count - 1) * LoopbackConfiguration.scanDwellSeconds
        emit(station, host: connection.name, .scan(id: id, dials: dials, scanSeconds: scanSeconds, why: nil))
        if !(station.dialHz.map(dials.contains) ?? false) {
            goTo(home, station: station)
        }
    }

    /// RP-4 §1.1, §4.3: a steady tone for an antenna tuner. It keys the station's transmitter, so it
    /// starts only while nothing is up on the station; a stop is always taken. The simulated modem
    /// has no radio to key: it says `ok`.
    private func tone(_ seconds: Int, id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard station.configuration.caps.tone else {
            refuse(.unsupported, "this modem keys no tuner tone", id: id, station: station, connection: connection)
            return
        }
        if seconds > 0 && isUp(on: station) {
            refuse(.busy, "a link or a call is up on the station", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
    }

    // MARK: - Beacons and the stations heard (RP-4 §4.4)

    private func stations(id: RPMIIdentifier?, station: Station, connection: HostConnection) {
        guard station.configuration.caps.heard else {
            refuse(.unsupported, "this modem keeps no stations heard", id: id, station: station, connection: connection)
            return
        }
        emit(station, host: connection.name, .stations(id: id, station.heard))
    }

    /// One beacon. The simulated channel is always clear, so one taken goes at once, and every other
    /// station whose modem reports the stations it hears hears it.
    private func beacon(
        _ wanted: RPMIBeacon, id: RPMIIdentifier?, station: Station, connection: HostConnection
    ) {
        let caps = station.configuration.caps
        guard caps.beacon else {
            refuse(.unsupported, "this modem sends no beacons", id: id, station: station, connection: connection)
            return
        }
        guard let first = connection.callsigns.first else {
            refuse(.refused, "no callsigns yet", id: id, station: station, connection: connection)
            return
        }
        let callsign = wanted.callsign ?? first
        guard connection.callsigns.contains(callsign) else {
            refuse(.notAuthorized, "\(callsign) is not this host's", id: id, station: station, connection: connection)
            return
        }
        guard !isUp(on: station) else {
            refuse(.busy, "a link or a call is up on the station", id: id, station: station, connection: connection)
            return
        }
        // A modem without the cap ignores the member.
        let dialHz = caps.dial ? wanted.dialHz : nil
        if let dialHz, dialHz != station.dialHz, !isScanning(dialHz, station: station) {
            refuse(.refused, "the radio is not on \(dialHz) Hz", id: id, station: station, connection: connection)
            return
        }
        answerOK(id, station: station, connection: connection)
        if let dialHz { goTo(dialHz, station: station) }
        let position = caps.position ? wanted.position?.heard : nil
        for other in stations where other !== station && other.configuration.caps.heard {
            hear(callsign, answers: connection.listening, position: position, at: other)
        }
        emit(station, host: connection.name, .beaconSent(RPMIBeaconSent(
            ref: wanted.ref, sent: true, dialHz: shownDial(of: station)
        )))
    }

    /// A beacon heard at `station`: kept as the last of its callsign, and told to every host there.
    private func hear(_ callsign: String, answers: Bool, position: RPMIPosition?, at station: Station) {
        let heard = RPMIHeard(
            callsign: callsign, kind: .beacon, answers: answers, dialHz: shownDial(of: station),
            position: station.configuration.caps.position ? position : nil, at: now()
        )
        station.heard.removeAll { $0.callsign == callsign }
        station.heard.insert(heard, at: 0)
        for host in station.hosts where host.hello {
            emit(station, host: host.name, .heard(heard))
        }
    }

    // MARK: - Moving the radio

    /// The station's dial, when its adapter reads it.
    private func shownDial(of station: Station) -> Int? {
        station.configuration.caps.dial ? station.dialHz : nil
    }

    private func isScanning(_ dialHz: Int, station: Station) -> Bool {
        station.scanning?.dials.contains(dialHz) ?? false
    }

    /// RP-4 §4.1: every host that has said `hello` hears where the dial went.
    private func tellDial(_ station: Station) {
        guard let dialHz = station.dialHz else { return }
        for host in station.hosts where host.hello {
            emit(station, host: host.name, .dial(id: nil, dialHz: dialHz))
        }
    }

    /// The radio to `dialHz`, when nothing holds it where it is; every host told.
    private func goTo(_ dialHz: Int, station: Station) {
        guard station.dialHz != dialHz, !isUp(on: station) else { return }
        station.dialHz = dialHz
        tellDial(station)
    }
}
