// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT OR Apache-2.0

import PackageDescription

let package = Package(
    name: "RadioPostKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "RadioPostKit", targets: ["RadioPostKit"]),
        .library(name: "RadioPostModem", targets: ["RadioPostModem"]),
        .library(name: "RadioPostOffice", targets: ["RadioPostOffice"]),
    ],
    targets: [
        .target(
            name: "RadioPostKit",
            dependencies: [],
            path: "Sources/RadioPostKit",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RadioPostModem",
            dependencies: ["RadioPostKit"],
            path: "Sources/RadioPostModem",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RadioPostOffice",
            dependencies: ["RadioPostKit"],
            path: "Sources/RadioPostOffice",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RadioPostVectors",
            dependencies: [],
            path: "Tests/RadioPostVectors",
            exclude: ["Fixtures/UPSTREAM.md"],
            resources: [
                .copy("Fixtures/vectors"),
                .copy("Fixtures/forms"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "RadioPostKitTests",
            dependencies: ["RadioPostKit", "RadioPostVectors"],
            path: "Tests/RadioPostKitTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "RadioPostModemTests",
            dependencies: ["RadioPostModem", "RadioPostKit", "RadioPostVectors"],
            path: "Tests/RadioPostModemTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "RadioPostOfficeTests",
            dependencies: ["RadioPostOffice", "RadioPostKit", "RadioPostVectors"],
            path: "Tests/RadioPostOfficeTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
