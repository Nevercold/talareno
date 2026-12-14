# Notes for App Review (English)

Talareno is a personal finance app with expense splitting for groups. There is no account and no backend; data is stored on the device and synced through the user's own iCloud (CloudKit), encrypted on the device.

To try it without bank data: Settings → "Beispieldaten laden" / "Load Sample Data" loads sample accounts and transactions. Statements can also be imported as CSV or CAMT files.

Bank connection (optional, Settings → Bank Connection): uses Enable Banking (enablebanking.com, a licensed account information service). Each user registers their own Enable Banking application with a key generated on the device, so it cannot be tested without such an account. The app works fully without it.

Groups: created under "Gruppen"/"Groups" and shared through CloudKit sharing (Messages collaboration or an invitation link). A second Apple Account is needed to test joining.

Exchange rates: the public ECB reference rate table is downloaded; no user data is sent.

Encryption: only Apple's system cryptography (CryptoKit) protects the user's own data; ITSAppUsesNonExemptEncryption is false.

Tips: three consumable in-app purchases; they unlock nothing.
