# Architecture

Talareno is a native Apple app without a backend. The local database is the source of truth; CloudKit is only
used to move encrypted records between the user's devices.

```
┌──────────────────── Packages/Core ────────────────────┐
│ Money · Encryption · Importing · Banking · Storage     │
│ Insights · Receipts · Sync                             │
└────────────────────────────────────────────────────────┘
      ▲                                ▲
  Apps/Talareno (SwiftUI)        TalarenoWidgets (reads a snapshot only)
      │
      ├── CKSyncEngine ──▶ iCloud private database (zone "Personal")
      └── HTTPS ─────────▶ Enable Banking API (optional) ──▶ bank
```

## Principles

1. **Local first.** Everything works offline and without iCloud. Sync is an add-on.
2. **No server.** wltr.digital operates no service that stores or processes user data. The only web presence is a
   static page used as the bank login redirect (`https://wltr.digital/talareno/eb/callback`, served without access
   logs from the wltr.digital website together with `/.well-known/apple-app-site-association`).
3. **Encrypt before upload.** Content is encrypted with our own keys before it reaches CloudKit, so privacy does
   not depend on Advanced Data Protection.
4. **Money is exact.** Amounts are `Int64` minor units plus an ISO 4217 currency. No floating point.
5. **AI stays on the device.** Only Apple's on-device model is used. Numbers are computed by code (tools), the
   model only chooses parameters and phrases answers.

## Data and sync

- **Storage:** SQLite via GRDB. The database file uses Data Protection `completeUntilFirstUserAuthentication`
  so background sync, widgets and intents work while the device is locked; receipt originals use `complete`.
- **Records:** each CloudKit record carries a random record name (`<Type>.<UUID>`), a schema version and one
  encrypted `payload` field. Relations (for example transaction → account) live inside the payload; no
  `CKRecord.Reference` is used, so the relationship graph is not visible to Apple.
- **Encryption:** AES-256-GCM with a 256-bit zone key; the record type, record name and zone name are bound as
  associated data, so a payload cannot be moved to another record. The zone key is stored in the iCloud Keychain
  (`kSecAttrSynchronizable`, `AfterFirstUnlock`).
- **Conflicts:** last writer wins **per field**, ordered by a hybrid logical clock stored inside the payload.
  Clocks from the future are clamped, so a manipulated peer cannot win every merge.
- **Receipts:** images are re-encoded without EXIF/GPS metadata and size-limited; the original is encrypted with
  a per-file key and uploaded as a `CKAsset`. The key and a small thumbnail travel in the encrypted payload.
- **Lifecycle:** iCloud account changes, full iCloud storage and a reset iCloud Keychain
  (`CKErrorUserDidResetEncryptedDataKey`) have explicit flows; after a reset the zone is recreated and local data
  is uploaded again. Passphrase-encrypted backups (PBKDF2-HMAC-SHA256, 600 000 iterations) cover the case where
  all devices and the keychain are lost.

## Bank connection (Enable Banking)

- Each user registers their **own** Enable Banking application in restricted mode and links their own accounts.
- The RSA key is generated on the device and never leaves the keychain; the user uploads a self-signed
  certificate. Every API call is authenticated with a short-lived RS256 JWT signed on the device.
- The bank login runs in `ASWebAuthenticationSession`; the redirect target is a static page that hands the URL
  back to the app via Universal Link. `state` is random, single-use and expires after 15 minutes.
- Banks allow about four unattended fetches per day; the client tracks a budget and backs off for six hours on
  rate-limit responses.

## What others can see

| Party | Sees | Never sees |
|---|---|---|
| Apple | Apple ID, that the app is used, number/size/timestamps of records, who shares with whom | amounts, names, descriptions, categories, receipts |
| wltr.digital | web server logs of the redirect page (IP, one-time code) | everything else |
| Enable Banking / bank | accounts, balances, transactions fetched (only if the bank connection is used) | categories, receipts, budgets |

## Widgets and intents

Widgets never open the database and need no keys: the app writes a small pre-formatted snapshot into the App
Group container after each change, respecting discreet mode.
