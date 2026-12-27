# RadioPostKit

Swift implementation of the [RadioPost](https://github.com/KK4ODA/RadioPost) protocols for iOS 26 and macOS 26.

RadioPost is email by amateur radio, with no central server. This package is a library others can use to build a client. The specifications are the contract; where this code and a specification disagree, the specification wins.

## Products

| Product | Specs | Role |
|---|---|---|
| `RadioPostKit` | RP-0 to RP-3 | CBOR, crypto, identity, messages, forms, session engines |
| `RadioPostModem` | RP-4 | Modem interface (RPMI): host side, loopback and TCP adapters |
| `RadioPostOffice` | RP-5 (client) | Login, public documents, enroll, renew, settings, direct reports. DNS discovery is injected: use `SystemDNSTXTResolver` on Apple platforms; the default `PostOfficeLookup` stays offline. |

Not included: gateway endpoints, post office operator endpoints, RP-6 (email at the post office door), RP-7 (gateway-to-gateway forwarding), RP-8 (alerts).

## Requirements

- Swift 6.2 or later
- iOS 26 / macOS 26
- Apple frameworks only (CryptoKit, Compression, Foundation, Network)

## Build and test

```
swift build
swift test
```

The package currently runs about 170 Swift Testing cases against the RadioPost test vectors (RP-0 to RP-5 client side, plus RP-4 lines and conversations).

Test vectors are a vendored snapshot of RadioPost's `vectors/` and `forms/`. Refresh them with:

```
Scripts/sync-vectors.sh /path/to/RadioPost
```

The path is not stored in this repo. `RADIOPOST_ROOT` works the same way.

## Docs

| | |
|---|---|
| [`docs/SPEC_NOTES.md`](docs/SPEC_NOTES.md) | Spec ambiguities and the reading this kit chose |
| [`docs/APP_PLAN.md`](docs/APP_PLAN.md) | Plan for the separate SwiftUI client |
| [`CHANGELOG.md`](CHANGELOG.md) | What landed |

## Licence

Code is under MIT or Apache-2.0, at your option. The specifications and test vectors are published by the RadioPost project under CC BY 4.0; credit that project when you use them.
