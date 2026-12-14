// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

/// The app's local database – the source of truth (docs/architecture.md). CloudKit only transports.
///
/// Encryption at rest: iOS Data Protection `completeUntilFirstUserAuthentication` on the file
/// (docs/architecture.md). SQLCipher is deliberately not used for now: Data Protection already encrypts
/// the file with a device key, and SQLCipher's key would need the same lock-screen trade-off.
/// Revisit if a threat model requires protection against forensic access to unlocked devices.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// In-memory database for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    /// On-disk database with WAL and the file protection class set on all SQLite files.
    public static func onDisk(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path)
            }
        }
        #endif
        return try AppDatabase(pool)
    }

    // MARK: Schema

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        #if DEBUG
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("iban", .text)
                t.column("bankName", .text)
                t.column("bankIdentificationHash", .text)
                t.column("openingBalanceMinor", .integer).notNull().defaults(to: 0)
                t.column("isArchived", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "category") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("systemKey", .text).unique()
                t.column("kind", .text).notNull()
                t.column("symbol", .text).notNull()
                t.column("parentID", .blob).references("category", onDelete: .setNull)
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "transaction") { t in
                t.primaryKey("id", .blob)
                t.column("accountID", .blob).notNull().references("account", onDelete: .cascade)
                t.column("bookingDate", .text).notNull()
                t.column("valueDate", .text)
                t.column("amountMinor", .integer).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("counterpartyName", .text)
                t.column("counterpartyIBAN", .text)
                t.column("purpose", .text)
                t.column("bookingText", .text)
                t.column("bankReference", .text)
                t.column("isPending", .boolean).notNull().defaults(to: false)
                t.column("categoryID", .blob).references("category", onDelete: .setNull)
                t.column("note", .text)
                t.column("fingerprint", .text)
                t.column("source", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "transaction_account_date", on: "transaction", columns: ["accountID", "bookingDate"])
            try db.create(index: "transaction_category", on: "transaction", columns: ["categoryID"])
            try db.execute(sql: """
                CREATE UNIQUE INDEX transaction_fingerprint ON "transaction"(accountID, fingerprint)
                WHERE fingerprint IS NOT NULL
                """)

            try db.create(table: "syncState") { t in
                t.column("recordType", .text).notNull()
                t.column("recordID", .blob).notNull()
                t.column("systemFields", .blob)
                t.column("fieldClocks", .text)
                t.column("needsUpload", .boolean).notNull().defaults(to: true)
                t.column("isDeleted", .boolean).notNull().defaults(to: false)
                t.primaryKey(["recordType", "recordID"])
            }
            try db.create(index: "syncState_pending", on: "syncState", columns: ["needsUpload"])

            for category in DefaultCategories.all {
                try category.insert(db)
            }
        }

        migrator.registerMigration("v2-sync") { db in
            try db.alter(table: "syncState") { t in
                t.add(column: "lastSyncedFields", .blob)
            }
            try db.create(table: "syncMeta") { t in
                t.primaryKey("key", .text)
                t.column("value", .blob).notNull()
            }
        }
        migrator.registerMigration("v3-budgets") { db in
            try db.create(table: "budget") { t in
                t.primaryKey("id", .blob)
                t.column("categoryID", .blob).notNull().unique().references("category", onDelete: .cascade)
                t.column("amountMinor", .integer).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v4-receipts") { db in
            try db.create(table: "receipt") { t in
                t.primaryKey("id", .blob)
                // A receipt survives when its transaction is deleted (can be re-attached).
                t.column("transactionID", .blob).references("transaction", onDelete: .setNull)
                t.column("contentType", .text).notNull()
                t.column("byteCount", .integer).notNull()
                t.column("digest", .text).notNull()
                t.column("recognizedText", .text)
                t.column("isPrivate", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "receipt_transaction", on: "receipt", columns: ["transactionID"])
        }
        migrator.registerMigration("v5-phase4") { db in
            try db.alter(table: "transaction") { t in t.add(column: "taxTag", .text) }
            try db.alter(table: "receipt") { t in t.add(column: "warrantyUntil", .text) }
            try db.create(table: "savingsGoal") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("symbol", .text).notNull()
                t.column("targetMinor", .integer).notNull()
                t.column("savedMinor", .integer).notNull().defaults(to: 0)
                t.column("currencyCode", .text).notNull()
                t.column("deadline", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }
        registerGroupMigration(&migrator)
        migrator.registerMigration("v8-account-total") { db in
            try db.alter(table: "account") { t in
                t.add(column: "includeInTotal", .boolean).notNull().defaults(to: true)
            }
        }
        registerContractMigration(&migrator)
        return migrator
    }
}
