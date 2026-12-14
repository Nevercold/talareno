# Talareno

Personal finance for iPhone, iPad and Mac – private by design.

Talareno keeps track of your accounts, recurring contracts, budgets and receipts, and splits shared expenses for
trips and households. Your data lives on your devices and in your own iCloud, encrypted with keys only your devices
hold. There is no Talareno server. Available in German and English.

> **Status:** early development, not yet on the App Store. Expect breaking changes.

## Features

- **Accounts and transactions** – import bank statements as CSV (columns are detected automatically and
  match the export layouts of Sparkasse, ING, DKB, N26 and similar banks) or ISO 20022 CAMT (052/053/054), or enter
  them by hand.
- **Bank connection (optional)** – fetch transactions directly from your bank through
  [Enable Banking](https://enablebanking.com), using your own Enable Banking application and a key that is
  generated on your device. No server in between.
- **Automatic categories** – learns from your corrections; rules and built-in keywords for common merchants.
- **Contracts and subscriptions** – detected from recurring payments, with price-increase alerts and a
  cancellation letter draft.
- **Month-end forecast** – "How much is left at the end of the month?", based on the payments still due.
- **Budgets, receipts and backups** – monthly budgets per category; receipts scanned on device (text
  recognition, metadata stripped) and attached to transactions; passphrase-encrypted backups and CSV export.
- **On-device AI** – ask questions about your spending or describe a transaction in a sentence. Uses Apple
  Intelligence on device only; numbers always come from your data, never from the model.
- **Groups and trips** – split expenses equally, by shares, by amounts or by receipt items; a shared pot; settle up
  with the fewest transfers and a GiroCode for each payment; trip review. Invite through Messages (the owner confirms
  each join) or an invitation link.
- **Cash and currencies** – a cash account takes over withdrawals as transfers, so nothing is counted twice; foreign
  currencies are converted with the ECB reference rate of the day (the whole public table is downloaded, conversion
  happens on device).
- **System integration** – widgets, a Live Activity for trips, a Control Center control, Siri and Shortcuts, and an
  Apple Watch app.

## Privacy

- Content is encrypted on the device (AES-256-GCM) before it is written to iCloud. The keys live in the iCloud
  Keychain, which is end-to-end encrypted – independent of whether Advanced Data Protection is enabled.
- Apple can see metadata such as the number and size of records, not amounts, names or receipts.
- Each group has its own key. Removing a member rotates it: the new key is sealed to every remaining member
  (X25519, HKDF-SHA256, AES-GCM) and the rotation is signed by the owner (Ed25519).
- See [docs/architecture.md](docs/architecture.md) for the full model and [SECURITY.md](SECURITY.md) for how to
  report vulnerabilities.

## Repository layout

| Path | Contents |
|---|---|
| `Packages/Core` | Swift package with all platform-independent logic: `Money`, `Encryption`, `Importing`, `Banking`, `Storage` (GRDB), `Insights`, `Receipts`, `Sync` (CloudKit). Fully unit-tested. |
| `Apps/Talareno` | SwiftUI app for iOS, iPadOS and macOS plus the widget extension. Project generated with XcodeGen. |
| `docs` | Architecture and security notes. |

## Building

Requirements: Xcode 27, macOS 27, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
# Logic and tests
cd Packages/Core && swift test

# App
cd Apps/Talareno
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig   # set your team
xcodegen generate
open Talareno.xcodeproj
```

Unsigned builds run without iCloud sync. Building with your own team requires your own bundle identifier,
CloudKit container and App Group (see `project.yml`).

## License

[Mozilla Public License 2.0](LICENSE). © wltr.digital
