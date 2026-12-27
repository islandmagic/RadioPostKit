# Changelog

## Unreleased

Move to RadioPost `2748ab7`: RP-0 1.10.1, RP-1 1.6.0, RP-2 1.6.0, RP-3 1.3.0, RP-4 1.12.0, RP-5 1.18.0.

- `CLAUDE.md` replaces the Cursor rules.

Breaking:

- **Breaking:** `ApplicationTicket` is `{id, status}`. A post office that approves by itself answers with the credential at once (RP-5 §6.7).
- **Breaking:** the `RPMIEvent` cases `heard`, `failed`, `status`, `quality` and `broadcast` each carry a struct, so that a new member no longer breaks a pattern. New cases: `arriving`, `stations`, `beaconSent`.
- **Breaking:** `ModemHostError.callFailed` carries an `RPMIFailure`.
- **Breaking:** the `RPMIRequest` cases `connect`, `broadcast` and `scan` carry more values, which adapters match on. New cases: `stations`, `beacon`.
- **Breaking:** `PDUType`, `FieldType`, `FormProblem` and `SignatureContext` have new cases: a `switch` over one needs them, or a `default`.

Fixed:

- A session statement whose address differs from its credential's only in letter case is accepted (RP-1 §6.3).
- Applying at a post office with automatic approval no longer throws (RP-5 §6.7).

Added:

- Addresses the kit sends are written in lowercase; `Address.lowercased` for programs (RP-0 §6.2). `Message.HeldFile.tooLarge` (RP-2). `LoginToken.renewOnly` (RP-5 §3.2).
- Forms: position, date and time, multiple choice, rows and heading fields; scale and unit; `FormTemplate(encoding:)`; shown text without a template (RP-2 §8).
- Modem interface: beacons, stations heard, calls through digipeaters, scan `stay`, broadcast dial (RP-4). The TCP adapter answers `beacon` and `stations` with `unsupported`.
- Post office client: gateway status, listening hours and sites (RP-5 §4.4, §4.6); form templates fetched and published (§6.8); device grants (§6.10); `PostOfficeKey.fingerprint` and `PostOfficeKey.followed` (RP-1 §7.3, §7.6).
- Applying by radio: `RadioApplication` and `ApplicantEngine`, which a `Carrier` runs (RP-3 §5.11, §5.12). An approved credential comes back unconfirmed: keep neither it nor the key until the user has compared the fingerprint.
- Lists (RP-5 §6.9), role mailboxes for their trustees (§6.13), and copies held at another post office, opened with the device's key (§6.12).

Earlier:

- RP-4 1.3.1 reconciliation: `*@host:port` is the same as `host:port`; a name mapped to bare `host:port` calls the name itself as the callsign; a TLS listener needs `TCPModemConfiguration.serverIdentity` and never falls back to plain TCP for want of a certificate. Spec notes for RP-4 §1–§9.5 moved to Resolved.
- RP-3 1.1.0 / RP-0 1.2.0 reconciliation: addresses compare as RP-0 §6.2 (`Address.same`, ASCII letter case only); after a challenge, the caller's proof is the challenge-form statement and `SessionProofs.nonce` is its `HELLO` nonce (RP-1 §6.4, RP-5 §6.6); a `partials` offset at or past the air form's end is taken as 0, and the receiver restarts that message; `Silence` ends a quiet link after 300 seconds unless `quality.receiving` (RP-3 §8). Spec notes for these RP-3 readings moved to Resolved.
- RP-1 1.1.0: `PostOfficeKey.knownOnlyFromDNS` and `dns_only_kids` vector coverage; shared `RadiopostTXTRecord.api(of:)` for multi-API TXT sets (`record_sets`); DNSSEC SHOULD documented as binding only validating resolvers.
- Refresh vendored vectors and forms to RadioPost `09ee049` (spec settlements through RP-5 1.3.0). RP-0 §6.1: of three `/` parts the base is the middle one (`W4/K1A/QRP` → `K1A`). RP-2 §2: receivers take empty `to`/`cc` and non-NFC text as they are; senders still normalise CR LF then CR to LF before NFC. RP-2 §5: inflate bound is 16 MiB, refused as `too-large`. RP-1 §5: DNS-only keys have no validity period. RP-4 §2: I-JSON lines (duplicate keys, lone surrogates, integers past ±(2⁵³−1) are `malformed`). RP-5: gateway lists keep the first record per callsign; `POST /direct` may carry the caller's `nonce`.
- Refresh vendored vectors and forms to RadioPost `96d5cb5` (0.1.0-beta.27). Adds `alerts.json` for RP-8. The kit does not implement alerts yet.
- Scaffold the package: `RadioPostKit`, `RadioPostModem`, `RadioPostOffice`, and vector fixtures synced from RadioPost `b977560`.
- Cursor rules for coding standards, Swift standards, and spec conformance.
- RP-0 conventions: deterministic CBOR, key IDs, context signatures, COSE_Sign1, JWS, content ID text, callsigns and their base, shared error codes. Vector tests: `cbor.json`, `jws.json`, identifier cases.
- RP-1 identity: credentials (COSE_Sign1), session statements (time and challenge form, called-station form), DNS TXT records, gateway trust and post office meeting. Vector tests: `credentials.json`, `statements.json`, `dns.json`.
- RP-2 messages and forms: canonical encoding, content IDs, air forms (none and raw DEFLATE), ICS-213 templates and shown text. Vector tests: `messages.json`, `forms.json`.
- RP-3 session protocol: PDU types, codecs and framing (`PDU`, `Framing`, `Deframer`), and sans-IO `CallerEngine` and `CalledEngine` that replay `session-01`, `-02`, `-03`, `-05` and the `queued.json` client session byte for byte; RP-7 §3.6 queued-mail offer and view rules. `PROOF` (RP-7) and progress reporting are deferred.
- RP-4 modem interface (`RadioPostModem`): JSON Lines wire codec; `ModemAdapter` and `ModemHost`; `Carrier` joining a session engine to a link; loopback adapter; JSON Lines over TCP/Unix; TCP adapter of §9.5 with TLS options. Replays `rpmi-lines`, `rpmi-conversations`, and `session-01` over RPMI.
- RP-5 client side (`RadioPostOffice`): `HTTPTransport`; login and API signatures; public documents and merged gateway lists; enroll, renew, settings, accept list, applications; station-to-station reports. Replays client flows from `api.json`, `jws.json`, `gateway-lists.json`, `api-exchanges`, `api-account`, `api-office`, `direct`. Not included: §5, §6.4, §7.
- RadioPostOffice DNS discovery: Darwin `SystemDNSTXTResolver` via the system resolver (`dnssd`); inject into `PostOfficeLookup(resolver:)`. Default `PostOfficeLookup()` still uses `UnavailableDNSResolver` and does not hit the network.
