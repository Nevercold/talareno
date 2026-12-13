// swift-tools-version: 6.2
// SPDX-License-Identifier: MPL-2.0
//
// Platform-independent app logic, split into small modules so each part
// (and each app extension) only depends on what it needs.
//
//   Money       – amounts, currencies, rounding, allocation, exchange rates
//   Encryption  – content keys, record payload encryption, file encryption
//   Importing   – bank statement import (CSV with automatic column detection, CAMT XML)
//   Banking     – Enable Banking "direct mode": on-device key, self-signed certificate, JWT, API client
//   Storage     – local SQLite database (GRDB): schema, migrations, import dedup, queries
//   Insights    – categorisation, recurring payments/contracts, price increases, duplicates, forecast
//   Splitting   – group expenses: split rules, balances, settle-up transfers, GiroCode (EPC QR)
//   Receipts    – receipt image sanitising (no EXIF/GPS, size limits), OCR text parsing, matching
//   Sync        – CloudKit via CKSyncEngine: encrypted payloads, per-field HLC merge, zone/key lifecycle

import PackageDescription

let strictSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "Core",
    platforms: [
        .iOS("27.0"),
        .macOS("27.0"),
    ],
    products: [
        .library(name: "Money", targets: ["Money"]),
        .library(name: "Encryption", targets: ["Encryption"]),
        .library(name: "Importing", targets: ["Importing"]),
        .library(name: "Banking", targets: ["Banking"]),
        .library(name: "Storage", targets: ["Storage"]),
        .library(name: "Insights", targets: ["Insights"]),
        .library(name: "Sync", targets: ["Sync"]),
        .library(name: "Receipts", targets: ["Receipts"]),
        .library(name: "Splitting", targets: ["Splitting"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "Money", swiftSettings: strictSettings),
        .target(name: "Encryption", swiftSettings: strictSettings),
        .target(name: "Importing", dependencies: ["Money"], swiftSettings: strictSettings),
        .target(name: "Banking", dependencies: ["Importing", "Money"], swiftSettings: strictSettings),
        .target(name: "Insights", dependencies: ["Money", "Importing"], swiftSettings: strictSettings),
        .target(
            name: "Storage",
            dependencies: ["Money", "Importing", .product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: strictSettings
        ),
        .target(name: "Sync", dependencies: ["Storage", "Encryption"], swiftSettings: strictSettings),
        .target(name: "Receipts", dependencies: ["Money", "Importing"], swiftSettings: strictSettings),
        .target(name: "Splitting", dependencies: ["Money"], swiftSettings: strictSettings),

        .testTarget(name: "MoneyTests", dependencies: ["Money"]),
        .testTarget(name: "EncryptionTests", dependencies: ["Encryption"]),
        .testTarget(name: "ImportingTests", dependencies: ["Importing", "Money"]),
        .testTarget(name: "BankingTests", dependencies: ["Banking", "Importing", "Money"]),
        .testTarget(name: "StorageTests", dependencies: ["Storage", "Importing", "Money"]),
        .testTarget(name: "InsightsTests", dependencies: ["Insights", "Importing", "Money"]),
        .testTarget(name: "SplittingTests", dependencies: ["Splitting", "Money"]),
        .testTarget(name: "ReceiptsTests", dependencies: ["Receipts", "Importing", "Money"]),
        .testTarget(name: "SyncTests", dependencies: ["Sync", "Storage", "Encryption", "Money", "Importing"]),
    ]
)
