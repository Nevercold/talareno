# Talareno – working notes

Native personal finance app (iOS, iPadOS, macOS) without a backend. Publisher: wltr.digital. License: MPL-2.0.
Public repository – keep internal planning in `docs/internal/` (git-ignored).

**Language:** code, comments, docs and commit messages are English. UI strings are German for now (localisation
via String Catalogs later). Talk to the user in German.

## Layout

- `Packages/Core` – all logic, no UI. Swift 6, strict concurrency, Swift Testing. Modules:
  `Money` (exact amounts), `Encryption` (content keys, payload/file/passphrase ciphers), `Importing` (CSV/CAMT),
  `Banking` (Enable Banking client, on-device key, JWT), `Storage` (GRDB schema, migrations, queries),
  `Insights` (categories, recurring payments, forecast), `Receipts` (image sanitising, OCR text parsing),
  `Sync` (CKSyncEngine, encrypted records, per-field HLC merge).
- `Apps/Talareno` – SwiftUI app + `TalarenoWidgets` extension. `project.yml` (XcodeGen) is the source of truth;
  the `.xcodeproj`, Info.plists and generated entitlements are not committed. macOS entitlements are hand-written
  (`*-macOS.entitlements`).
- The bank login redirect page and `apple-app-site-association` live in the wltr.digital website repository
  (`public/talareno/eb/callback`, `public/.well-known`), not here. Privacy policy:
  https://wltr.digital/de/rechtliches/datenschutz-talareno

## Rules

- Money never uses floating point; all arithmetic throws on overflow or currency mismatch.
- Nothing user-related leaves the device unencrypted except bank API calls. New synced fields go into the
  encrypted payload – CloudKit cannot encrypt existing schema fields later.
- No `CKRecord.Reference`s (they are never encrypted).
- On-device AI only (`SystemLanguageModel`); numbers come from tools, not from the model.
- UI follows Apple's Human Interface Guidelines: tabs navigate, toolbars act; Liquid Glass only on controls;
  amounts never conveyed by colour alone; sheets pair Cancel with Save.

## Commands

```sh
cd Packages/Core && swift test                                 # logic tests
cd Apps/Talareno && xcodegen generate                          # after changing project.yml or adding files
xcodebuild -project Talareno.xcodeproj -scheme Talareno \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
make -C Apps/Talareno upload                                   # archive + upload to TestFlight (needs local config)
```

Signing and App Store Connect credentials live in `Apps/Talareno/Config/*.local.*` (git-ignored).
