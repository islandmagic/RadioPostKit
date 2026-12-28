# RadioPostKit

Swift implementation of the [RadioPost](https://github.com/KK4ODA/RadioPost) protocols for iOS 26 and macOS 26.

RadioPost is email by amateur radio, with no central server. This package is a library others can use to build a client. The specifications are the contract; where this code and a specification disagree, the specification wins.

## Products

| Product | Specs | Role |
|---|---|---|
| `RadioPostKit` | RP-0 to RP-3 | CBOR, crypto, identity, messages, forms, session engines, applying by radio |
| `RadioPostModem` | RP-4 | Modem interface (RPMI): host side, loopback and TCP adapters |
| `RadioPostOffice` | RP-5 (client) | Login, public documents, gateway status, enroll, device grants, renew, settings, forms, lists, role mailboxes, held copies, direct reports. DNS discovery is injected: use `SystemDNSTXTResolver` on Apple platforms; the default `PostOfficeLookup` stays offline. |

Not included: the gateway's part (RP-3's post office link, RP-5 §5), the operators' endpoints (RP-5 §7), the holder's request for copies (`POST /held-copies/fetch`), RP-6 (email at the post office door), RP-7 (gateway-to-gateway forwarding), RP-8 (alerts).

## Specification versions

As a client, at RadioPost `2748ab7`. The protocol version is 1.

| Spec | Version |
|---|---|
| RP-0 Conventions | 1.10.1 |
| RP-1 Identity | 1.6.0 |
| RP-2 Messages and forms | 1.6.0 |
| RP-3 Session | 1.3.0 |
| RP-4 Modem interface | 1.12.0 |
| RP-5 Post office API | 1.18.0 |

## Requirements

- Swift 6.2 or later
- iOS 26 / macOS 26
- Apple frameworks only (CryptoKit, Compression, Foundation, Network)

## Build and test

```
swift build
swift test
```

The package currently runs 260 Swift Testing tests against the RadioPost test vectors (RP-0 to RP-5 client side, plus RP-4 lines and conversations).

Test vectors are a vendored snapshot of RadioPost's `vectors/` and `forms/`. Refresh them with:

```
Scripts/sync-vectors.sh /path/to/RadioPost
```

The path is not stored in this repo. `RADIOPOST_ROOT` works the same way.

## Docs

| | |
|---|---|
| [`docs/SPEC_NOTES.md`](docs/SPEC_NOTES.md) | Spec ambiguities and the reading this kit chose |
| [`CHANGELOG.md`](CHANGELOG.md) | What landed |

## Licence

Code is under the [MIT license](LICENSE).

The test vectors and forms in `Tests/RadioPostVectors/Fixtures/` are not: they are unmodified copies from the [RadioPost](https://github.com/KK4ODA/RadioPost) project, by KK4ODA and RadioPost contributors, under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Credit that project when you use them.
