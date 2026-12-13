# Security Policy

Talareno handles personal financial data, so security reports are taken seriously.

## Reporting a vulnerability

Please **do not open a public issue**. Instead, use GitHub's
[private vulnerability reporting](https://github.com/Nevercold/talareno/security/advisories/new) or email
**security@wltr.digital**.

Include what you found, how to reproduce it and the affected version. You will get an answer within a week.

## Scope

- The app (`Apps/Talareno`) and its widget extension
- The logic package (`Packages/Core`), in particular `Encryption`, `Sync` and `Banking`
- The bank login redirect page `https://wltr.digital/talareno/eb/callback`

The design is described in [docs/architecture.md](docs/architecture.md). Reports about the cryptographic design,
key handling, the bank login flow or data that leaves the device unencrypted are especially welcome.
