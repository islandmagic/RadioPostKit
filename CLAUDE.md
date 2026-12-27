# RadioPostKit

Swift implementation of the [RadioPost](https://github.com/KK4ODA/RadioPost) protocols (RP-0 to RP-5, the client's part), for others to build clients on. Used by `../BlueCrane`.

## Commands
- `swift build`, `swift test`
- `Scripts/sync-vectors.sh ../vendor/RadioPost` refreshes the test vectors

## Layout
- `Sources/RadioPostKit/`: RP-0 to RP-3 (CBOR, crypto, identity, messages, forms, session)
- `Sources/RadioPostModem/`: RP-4 (wire codec, host, adapters)
- `Sources/RadioPostOffice/`: RP-5 client side (login, documents, account, direct)
- `Tests/`: one test target per library, plus `RadioPostVectors` for shared fixtures
- `docs/SPEC_NOTES.md`: ambiguities and the readings chosen

## Spec conformance
- The [specifications](https://github.com/KK4ODA/RadioPost/tree/main/spec) are the contract. Where a program and a specification disagree, the specification wins. Upstream Rust (`core/`) is reference reading only, never a substitute.
- Doc comments and tests cite `RP-n §x.y`.
- Never alter strings the spec fixes: signature contexts, error names, form text.
- Decode strictly: refuse anything not in deterministic CBOR form (RP-0 §4.1). Keep unknown map keys, which are part of the content ID. Ignore unknown JSON members (RP-0 §4.2).
- Never guess silently. Log anything unclear in `docs/SPEC_NOTES.md` with the reading chosen and why.

## Test vectors
- A vendored snapshot under `Tests/RadioPostVectors/Fixtures/`. Never edit one by hand; sync from upstream.
- A mismatch against a vector is a kit bug, never a reason to change the vector.
- Test keys never appear outside tests. Private keys are never logged.

## Swift
- Swift 6 language mode, strict concurrency. iOS 26 and macOS 26 or later.
- Prefer structs and `Sendable` value types over classes.
- Apple frameworks only (CryptoKit, Compression, Foundation, Network, URLSession). No third-party dependencies, no UI framework imports.
- Typed errors, mapped to RP-0 §9.3 names where the protocol defines one.
- Every source file starts with `// SPDX-License-Identifier: MIT OR Apache-2.0`.
- Callers can cancel; guard for re-entry; set up and tear down devices and links cleanly.

## Code
- Short, clear, maintainable. Small functions with one job; no duplicated logic; hide implementation details.
- Names say why a thing exists. No unusual abbreviations.
- Named constants instead of magic numbers, at the top of the file or in a constants file.
- Comments say why, not what. Document APIs, complex algorithms and side effects that are not obvious. Keep descriptions concise. Don't remove existing comments.
- Leave code cleaner than you found it.

## Testing
- Swift Testing (`@Test`, `#expect`, parameterized cases). Test all new functionality, edge cases and errors; write the test before fixing a bug.
- Parameterize over vector cases; compare bytes and verdicts exactly.
- Inject clock, nonces and transport. No network in unit tests.
- Resolve every new warning from `swift build` and `swift test` before calling work done.
