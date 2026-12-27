# Spec notes

Ambiguities found while implementing RadioPost in Swift. Each entry records the reading chosen for this kit. Check against the vectors and the upstream Rust reference before opening an upstream issue.

## Open

### vectors/README — deterministic signatures

"A correct signer reproduces `signature_hex` exactly" holds only for deterministic RFC 8032 signers. Hedged (randomized) Ed25519 signers are valid too; CryptoKit may produce them.

**Reading:** signing goes through a `Signer` protocol. In vector replays, the test signer verifies the kit's signed input against the vector's signature, then returns that signature. Verification always uses CryptoKit.

### Replays — hedged signatures

As above (vectors/README): replays inject a `Signer` that finds the vector's signature among those the vector's side wrote and returns it only if it verifies over the kit's own signed input, so the engines' statements and signing contexts are checked as well as their framing.

### RP-1 §6.5, RP-0 §6.2 — the called station's own address

A sender writes its address in lowercase before signing it, but `WELCOME` carries no address: the caller rebuilds the called station's statement from the credential. A called station whose credential was issued in capitals, and which signed the lowercase form, would fail the caller's check.

**Reading:** the called station signs its address as its credential writes it, as the reference does. The caller's own statement is lowercase, since `HELLO` carries the address it signed.

## Resolved

Settled in RadioPost RP-0 1.2.0 through RP-5 1.3.0, and RP-4 1.3.1 (vectors tip `09ee049`), and checked again at `2748ab7`.

### RP-0 §3 — minimum client

Client MUST is RP-1 §4–§6, §7.1, §7.2 and §8, RP-2, RP-3 (call and answer, §10). MAY is RP-4 as host and RP-5 §3, §4 and §6. The kit still implements the MAY surface; it stays optional for conformance.

### RP-0 §4.1 — nesting and lengths

The specs set no limit on nesting. The decoder refuses lists and maps more than 32 deep, as the reference does, so that hostile bytes cannot exhaust the stack, and refuses a length longer than the bytes left before it reserves anything for it.

### RP-0 §4.3, RP-2 §2 — NFC and line endings

Senders turn CR LF, then a lone CR, into LF before NFC. Receivers neither check nor change text (including non-NFC); it is part of the content ID.

### RP-0 §6.1 — base callsign with three path parts

Of three parts the base is the middle one; the length rule applies to two parts only (`W4/K1A/QRP` → `K1A`).

### RP-0 §6.2, RP-3 §10 — comparing addresses

Two addresses are the same when they differ only in the case of ASCII letters, in either part. `Address.same` / `among` fold ASCII `A`–`Z` only; a letter outside ASCII is compared as it is. Engines use this for “addressed to” (RP-3 §10), and statements for the credential's address and the replay cache (RP-1 §6.3).

### RP-0 §6.2 — writing addresses

A sender writes both parts in lowercase, ASCII letters only (`Address.lowercased`). The kit does so for the addresses it sends itself: `HELLO` and the caller's statement, `/enroll`, `/applications` and the accept list. A `Message` is encoded as the program built it, so a program lowercases what its user typed first. Nothing received is changed.

### RP-1 §5 step 3 — key validity at `issued`

A key known only from DNS has no validity period and passes step 3; an info document's `not_before` / `not_after` apply to keys it lists. The kit models that with `PostOfficeKey.knownOnlyFromDNS` (no period); `credentials.json` covers it with `dns_only_kids`.

### RP-1 §7.1 — DNSSEC on iOS

The SHOULD binds only a verifier that validates DNSSEC, so a non-validating default is conformant. Lookups stay behind `DNSTXTResolver`: `UnavailableDNSResolver` by default, `SystemDNSTXTResolver` for Apple hosts. A host that wants DoH and the resolver's AD flag can inject its own resolver.

### RP-1 §7.1 — more than one API record

The same URL twice is one; two different URLs leave the API unknown (`RadiopostTXTRecord.api(of:)`, `dns.json` `record_sets`).

### RP-2 §2 — empty recipients

A message with no address in `to` or `cc` is taken as it is (a post office's Bcc-only email). Decode does not refuse it. "At least one in `to` or `cc`" binds clients only.

### RP-2 §4 — bytes after a DEFLATE stream

Compression 1 is exactly one raw DEFLATE stream; a stream that does not end, or that has bytes after its final block, is `malformed`. Apple's Compression framework does not report unused input the way zlib's `unused_data` does, so the kit finds the shortest prefix that inflates completely; that matches the rule.

### RP-2 §5 — inflated size

A station MUST inflate to at least 16 MiB and MAY refuse more as `too-large`. The kit refuses past 16 MiB as `too-large`.

### RP-2 §8.1, RP-5 §6.8 — a template from its CBOR

`FormTemplate(encoding:)` takes only bytes the template encodes to again. An unknown key, or an optional member written out with its default (`required: false`), makes it no template, although RP-0 §4.1 otherwise has a receiver ignore unknown keys: the fingerprint covers every byte.

### RP-3 §2 — one `ERROR` for a broken frame stream

A frame that does not decode or is too large is answered with `ERROR` and the session ends. The engine sends the `ERROR`, emits `refused` and `end`, and ignores any further bytes. `ERROR` has no `fatal` key in these answers (default true).

### RP-3 §5.1, RP-1 §6.4 — an unsigned `HELLO` and the caller's proof

`CallerConfig.signsHello` (default true) lets the program leave `HELLO` unsigned when its clock is wrong. An unsigned `HELLO` carries no key 15. After `AUTH`, the caller's proof is the challenge-form statement and the `AUTH` signature, and `SessionProofs.nonce` is the caller's `HELLO` nonce for RP-5 §6.6. The called engine answers a missing signature, a skewed clock or a replayed nonce with `WELCOME` `sign`.

### RP-3 §5.2 — subject character boundary

A waiting subject is cut to the longest part of at most 40 bytes of UTF-8 that ends between two Unicode scalar values; grapheme clusters are not considered. `WaitingEntry.cutSubject` iterates scalars; `pdus.json` `subjects` covers a cut inside a grapheme.

### RP-3 §5.2, §7, §10 — `partials` and an offset at or past the end

The called engine sends the rest of any waiting message listed under `partials`, from the offset given, and ignores the others. An offset at or past the air form's end is taken as 0 (the whole message). The receiver starts that message over when a piece arrives at offset 0 and it already held to the end or past it.

### RP-3 §5.7, §8 — end of the called side

The station called answers with what it owes, and nothing when it owes nothing. `CalledEngine.isOver` becomes true only on an error or `linkClosed()`; it never hangs up a session that is going well.

### RP-3 §5.8 — the caller's `HELLO` with a credential hash only

The called engine (no credential store of its own) always answers a hash-only `HELLO` with `status` `credential`, and then checks the statement as if the `HELLO` had carried the credential.

### RP-3 §8 — silence

The 300 seconds run from the last bytes that arrived, and stop while the modem's last `quality` says `receiving` true; without `caps.quality` nothing stops them. Other events do not restart them. `Silence` in RadioPostModem implements that rule; `Carrier` ends the link when it is over.

### RP-4 §1, §2 — transport beyond the machine (gap G4)

An adapter built into the host may hand RPMI as the program's own values; §2's transport and framing are then not used. The kit models RPMI as a typed Swift protocol for in-process adapters and keeps the JSON Lines codec for the vectors and for macOS.

### RP-4 §2 — `id` on a typed request

A request without `id` gets no `ok`; an `error` answering it, or its `status` or `dial` answer, still comes without an `id`. `ModemHost` gives every request an `id` from 1 except `send`, as the Rust host does. Adapters emit `ok` only when `id` is present.

### RP-4 §2 — what an `id` is, in JSON

Lines are I-JSON (RFC 7493): integers with no fraction or exponent, within ±(2⁵³−1); a member named twice, a lone surrogate, or a non-finite number is not I-JSON (`malformed`). A lone surrogate is refused, never turned into U+FFFD. An `id` is a JSON string or such an integer only.

### RP-4 §2, §7 — which check fails first

A line that is not JSON, or has no `op`, is `malformed`; then `hello` first (`refused`); then a known `op` (`unsupported`); then the members (`malformed`). No change was needed.

### RP-4 §5 — `ref` on a modem without `delivery`

The adapter ignores `ref` when `caps.delivery` is false and never says `delivered`. The `Carrier` sends its `t<N>` refs always and reads `delivered` only when it comes.

### RP-3 §5.11 — an application with a code

`name` is required only without a tag (RP-5 §6.11 check 1), so an application with a code leaves it out.

### RP-3 §5.11 — `malformed` in answer to `APPLY`

A station that does not know `APPLY` answers `malformed`, and so does one whose post office found the application malformed. The two cannot be told apart; the kit reports both as `notTaken`, with the text when one came.

### RP-3 §5.12 — an answer that lacks what its status needs

`APPLIED` that is pending without `expires`, or approved without a readable credential, is not taken as an answer. The reference takes a pending one without `expires`.

### RP-4 §5, RP-3 §7 — who hangs up, and the refs

`Carrier` sends `disconnect` only on the caller's side, once `engine.isOver` and no bytes are queued. Refs are `t<N>` with the caller's N odd and the called side's even, as the Rust host numbers them. The vectors' host-side rule compares `id` and `ref` up to a one-to-one renaming per connection.

### RP-4 §5 — events have one reader

Outside the spec. `events` is a single-reader `AsyncStream`; `carry` is the reader while a session is carried.

### RP-4 §6 — `broadcast` in the loopback

A `data` member is its bytes; a writer sets pad bits to zero. The kit re-encodes base64 (as the Rust adapters do); the Python reference passes the sender's text through. Vectors compare `data` as bytes, so either is fine.

### RP-4 §9.5 — `remote`, callsigns and `*`

`CALLSIGN@host:port` calls that callsign; `host:port` and `*@host:port` call with `*`; a name mapped to `CALLSIGN@host:port` calls that callsign; a name mapped to bare `host:port` calls the name itself as the callsign. IPv6 is `[addr]:port`. Any other `remote` fails `refused`.

### RP-4 §9.5 — the 200 bytes and the 30 seconds

The 200 bytes are the line without its LF; a longer line, or one that is not ASCII, ends the connection. The 30 seconds run from the connection to the whole line, on both sides.

### RP-4 §9.5 — bytes after the opening line

Bytes after the LF belong to the link and are delivered as the first `received`.

### RP-4 §9.5 — TLS

The pin is SHA-256 of the leaf certificate's DER. Plain TCP is the operator's choice for a mesh (`TCPSecurity.plain`), never what happens for want of a certificate: a TLS listener (`system` or `pinned`) needs a `serverIdentity`, and without one `listen` fails rather than falling back to plain TCP.

### RP-4 §2, §4 — a call through digipeaters on an older adapter

An adapter ignores members it does not know, so one older than `via` would place the call direct. `ModemHost.connect` compares `via` with `caps.via` first and throws `unsupported` itself.

### RP-4 §4.4 — the square at the antimeridian

180° east and 90° north belong to the last square (`RR99xx`), as RP-2 §8.4 clamps them. The loopback modem does so; the reference's gives `RR00aa`. No vector covers it.

### RP-5 §1 — reading an error

`code`, then `name`, then the status. 403 and 422 alone name no one error. 410 is in the table of statuses (§6.12) but not in the list of those a reader takes an error from, so a bare 410 names none either. `Retry-After` is in seconds; an HTTP date is ignored. `Problem.name` keeps the name as written.

### RP-5 §3.2, §6.1, §6.7 — base URL spelling

The base URL is signed exactly as the record gives it, with no `/` at the end, and nothing is normalised. The kit uses the URL as constructed (from DNS `t=api` or the caller).

### RP-5 §4.4 — several APIs, several domains, and lists not held

Entries with the same `api` are one post office: its list is fetched once, checked with any of their keys, and kept under the first domain. When that list is left out, every domain naming the API is left out. An entry for the home's own domain is passed over. A list that names a callsign twice counts once, by its first record. Ambiguity needs two post offices. Refresh and last-verified caching remain for the program that holds the lists.

### RP-5 §4.4 — the types inside a gateway record

§4.4's table fixes each member's type; a member of another type is ignored, as an unknown one is. `hours` is free text. The kit keeps every member as JSON and reads the typed ones (`callsign`, `operator`, `grid`, `place`, `hours`, `internet`, `updated`, `seen`, `listens`, `site`, and a channel's `station`); a caller that knows a modem filters channels with `channels(knownModems:)`.

### RP-5 §4.4 — windows that never close

The spec does not say how a reader finds that windows cover every moment. The kit follows windows from one to the next 64 times, as the reference does, then takes them as always open. This also bounds the work a hostile list can ask for.

### RP-5 §4.6 — a report from a clock ahead

"Within 15 minutes of the reader's clock" is taken both ways: a report more than 15 minutes in the reader's future is not current either.

### RP-5 §6.1, §6.10 — what a client sends with a grant

The client leaves out `address` and `operator`, which the grant's credential names, and refuses to send a grant made for another base URL. It takes only a credential for its own device key, with the granting credential's address and operator.

### RP-1 §7.3 — following keys

`PostOfficeKey.followed` finds the key that signed the client's credential by its ID and by checking the credential's signature with it: a key ID is 4 bytes, so it alone proves nothing. When DNS gives keys but the info document does not come, DNS's keys alone replace those held, as the text says. An info document that lists no keys changes nothing.

### RP-5 §6.12 — opening a held copy

There are no vectors for held copies. The tests open a sample sealed by the reference's own code (`seal_to_devices` in `core/api/src/sealing.rs` at `2748ab7`), and copies sealed in the tests from the text. The other direction, the reference opening what the kit seals, was not tried: the kit never seals. A sealed key under another first line makes the whole copy `malformed`; the reference passes over it.

### RP-5 §6.12 — `404` at the holder

It means either that the holder keeps nothing for the account or that its last answer did not list this device. The two cannot be told apart, so `heldCopies()` returns nothing for both.

### RP-5 §6.9 — paths and unknown values

An address in a path is lowercase with its `@` as it is, as the vectors write it. A role, or a member's state, that the kit does not know is left out or `nil`, and never fails the whole answer.

### RP-5 §6.1, §6.7 — what a client checks before it sends

Two sender rules apply to whoever sends: callsigns in uppercase (RP-0 §6.1) and addresses in lowercase (RP-0 §6.2). The kit lowercases addresses; it passes callsigns through and leaves them to its caller. Only a credential it receives is checked.

### RP-5 §6.3 — does `PUT /settings` replace or merge

`PUT` replaces the settings whole: a member left out takes its default. The client reads, changes, and sends all held fields; it sends the members that are set and treats any 2xx as done.
