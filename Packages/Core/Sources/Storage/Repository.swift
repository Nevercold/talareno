// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

public struct ImportSummary: Equatable, Sendable {
    public var inserted: Int
    public var duplicates: Int
    public var replacedPending: Int
}

public struct CategoryTotal: Equatable, Sendable, FetchableRecord, Decodable {
    public var categoryID: UUID?
    public var currencyCode: String
    public var totalMinor: Int64
    public var count: Int
}

extension AppDatabase {
    // MARK: Accounts

    public func save(_ account: Account) throws {
        var account = account
        try writer.write { db in
            account.updatedAt = Date()
            try account.save(db)
            try markDirty(db, type: "Account", id: account.id)
        }
    }

    public func accounts(includeArchived: Bool = false) throws -> [Account] {
        try writer.read { db in
            var request = Account.order(Column("name").collating(.localizedCaseInsensitiveCompare))
            if !includeArchived { request = request.filter(Column("isArchived") == false) }
            return try request.fetchAll(db)
        }
    }

    /// The given accounts that still exist, archived ones included. Bank links are stored outside the
    /// database, so they can point to accounts the user (or another device) deleted in the meantime.
    public func existingAccountIDs(among ids: some Collection<UUID>) throws -> Set<UUID> {
        try writer.read { db in
            Set(try Account.fetchAll(db, keys: Array(ids)).map(\.id))
        }
    }

    /// SQLite's result code if the error came from the database. For messages without raw SQL.
    public static func databaseErrorCode(_ error: any Error) -> Int? {
        (error as? DatabaseError).map { Int($0.extendedResultCode.rawValue) }
    }

    /// The account a bank account belongs to: by Enable Banking's stable hash, else by IBAN.
    public func account(identificationHash: String?, iban: String?) throws -> Account? {
        try writer.read { db in
            if let identificationHash, !identificationHash.isEmpty,
               let match = try Account.filter(Column("bankIdentificationHash") == identificationHash).fetchOne(db) {
                return match
            }
            if let iban = iban.map(IBAN.normalize), !iban.isEmpty {
                return try Account.filter(Column("iban") == iban).fetchOne(db)
            }
            return nil
        }
    }

    /// Sets the opening balance so that the computed balance equals the bank's booked balance.
    /// Imports only reach back about 90 days, so without this the balance misses everything before.
    @discardableResult
    public func alignBalance(accountID: UUID, to bankBalance: Money) throws -> Bool {
        try writer.write { db in
            guard var account = try Account.fetchOne(db, key: accountID), account.currency == bankBalance.currency else { return false }
            let sql = #"SELECT COALESCE(SUM(amountMinor), 0) FROM "transaction" WHERE accountID = ? AND currencyCode = ? AND isPending = 0"#
            let sum = try Int64.fetchOne(db, sql: sql, arguments: [accountID, account.currencyCode]) ?? 0
            let (opening, overflow) = bankBalance.minorUnits.subtractingReportingOverflow(sum)
            guard !overflow else { throw MoneyError.overflow }
            guard opening != account.openingBalanceMinor else { return false }
            account.openingBalanceMinor = opening
            account.updatedAt = Date()
            try account.update(db)
            try markDirty(db, type: "Account", id: accountID)
            return true
        }
    }

    /// Moves transactions with the given import fingerprints from one account to another, keeping
    /// categories, notes and receipts. Used to split a bank link that used to import into one account.
    @discardableResult
    public func reassignTransactions(fingerprints: Set<String>, from source: UUID, to target: UUID) throws -> Int {
        guard source != target, !fingerprints.isEmpty else { return 0 }
        return try writer.write { db in
            let records = try TransactionRecord
                .filter(Column("accountID") == source && fingerprints.contains(Column("fingerprint")))
                .fetchAll(db)
            for var record in records {
                record.accountID = target
                record.updatedAt = Date()
                try record.update(db)
                try markDirty(db, type: "Transaction", id: record.id)
            }
            return records.count
        }
    }

    public func deleteAccount(id: UUID) throws {
        try writer.write { db in
            let transactionIDs = try UUID.fetchAll(db, sql: #"SELECT id FROM "transaction" WHERE accountID = ?"#, arguments: [id])
            _ = try Account.deleteOne(db, key: id)
            try markDeleted(db, type: "Account", id: id)
            for transactionID in transactionIDs { try markDeleted(db, type: "Transaction", id: transactionID) }
        }
    }

    // MARK: Categories

    public func categories() throws -> [TransactionCategory] {
        try writer.read { db in try TransactionCategory.order(Column("sortOrder"), Column("name")).fetchAll(db) }
    }

    public func save(_ category: TransactionCategory) throws {
        try writer.write { db in
            try category.save(db)
            try markDirty(db, type: "TransactionCategory", id: category.id)
        }
    }

    // MARK: Transactions

    public func save(_ transaction: TransactionRecord) throws {
        var transaction = transaction
        try writer.write { db in
            transaction.updatedAt = Date()
            try transaction.save(db)
            try markDirty(db, type: "Transaction", id: transaction.id)
        }
    }

    public func setCategory(_ categoryID: UUID?, forTransaction id: UUID) throws {
        try writer.write { db in
            guard var transaction = try TransactionRecord.fetchOne(db, key: id) else { return }
            transaction.categoryID = categoryID
            transaction.updatedAt = Date()
            try transaction.update(db)
            try markDirty(db, type: "Transaction", id: id)
        }
    }

    public func deleteTransaction(id: UUID) throws {
        try writer.write { db in
            _ = try TransactionRecord.deleteOne(db, key: id)
            try markDeleted(db, type: "Transaction", id: id)
        }
    }

    /// Imports bank data into an account in one database transaction.
    ///
    /// - Booked entries are deduplicated by fingerprint (re-importing an overlapping export is safe).
    /// - Pending entries of the same source are replaced on every import, because banks change
    ///   them (amount, text) until they are booked.
    public func importTransactions(_ imported: [ImportedTransaction], into accountID: UUID, source: TransactionRecord.Source, now: Date = Date()) throws -> ImportSummary {
        try writer.write { db in
            var summary = ImportSummary(inserted: 0, duplicates: 0, replacedPending: 0)

            let stalePending = try TransactionRecord
                .filter(Column("accountID") == accountID && Column("isPending") == true && Column("source") == source.rawValue)
                .fetchAll(db)
            for record in stalePending {
                try record.delete(db)
                try markDeleted(db, type: "Transaction", id: record.id)
            }
            summary.replacedPending = stalePending.count

            let known = try Set(String.fetchAll(db, sql: #"SELECT fingerprint FROM "transaction" WHERE accountID = ? AND fingerprint IS NOT NULL"#, arguments: [accountID]))
            var seen = known
            for entry in imported {
                guard !seen.contains(entry.fingerprint) else {
                    summary.duplicates += 1
                    continue
                }
                seen.insert(entry.fingerprint)
                let record = TransactionRecord(imported: entry, accountID: accountID, source: source, now: now)
                try record.insert(db)
                try markDirty(db, type: "Transaction", id: record.id)
                summary.inserted += 1
            }
            return summary
        }
    }

    /// Transactions, newest first. Dates are inclusive ISO strings or `BankDate`s.
    public func transactions(accountID: UUID? = nil, from: BankDate? = nil, to: BankDate? = nil, limit: Int? = nil) throws -> [TransactionRecord] {
        try writer.read { db in
            var request = TransactionRecord.all()
            if let accountID { request = request.filter(Column("accountID") == accountID) }
            if let from { request = request.filter(Column("bookingDate") >= from.description) }
            if let to { request = request.filter(Column("bookingDate") <= to.description) }
            request = request.order(Column("bookingDate").desc, Column("createdAt").desc)
            if let limit { request = request.limit(limit) }
            return try request.fetchAll(db)
        }
    }

    /// Current balance: opening balance plus all bookings (`includePending` adds pending ones).
    public func balance(accountID: UUID, includePending: Bool = false) throws -> Money? {
        try writer.read { db in
            guard let account = try Account.fetchOne(db, key: accountID) else { return nil }
            let sql = #"SELECT COALESCE(SUM(amountMinor), 0) FROM "transaction" WHERE accountID = ? AND currencyCode = ?"#
                + (includePending ? "" : " AND isPending = 0")
            let sum = try Int64.fetchOne(db, sql: sql, arguments: [accountID, account.currencyCode]) ?? 0
            let (total, overflow) = account.openingBalanceMinor.addingReportingOverflow(sum)
            guard !overflow else { throw MoneyError.overflow }
            return Money(minorUnits: total, currency: account.currency)
        }
    }

    /// Sum of bookings per category in a date range – basis for budgets and the monthly overview.
    /// `expensesOnly` keeps negative amounts only. Transfers between own accounts (category kind
    /// `transfer`, e.g. a cash withdrawal into the cash account) are neither spending nor income.
    public func totalsByCategory(from: BankDate, to: BankDate, expensesOnly: Bool = true) throws -> [CategoryTotal] {
        try writer.read { db in
            try CategoryTotal.fetchAll(db, sql: """
                SELECT categoryID, currencyCode, SUM(amountMinor) AS totalMinor, COUNT(*) AS count
                FROM "transaction"
                WHERE bookingDate BETWEEN ? AND ? AND isPending = 0 \(expensesOnly ? "AND amountMinor < 0" : "")
                  AND (categoryID IS NULL OR categoryID NOT IN (SELECT id FROM category WHERE kind = 'transfer'))
                GROUP BY categoryID, currencyCode
                ORDER BY totalMinor
                """, arguments: [from.description, to.description])
        }
    }

    /// Observation for SwiftUI: emits the transactions whenever they change.
    public func observeTransactions(accountID: UUID? = nil, limit: Int = 500) -> ValueObservation<ValueReducers.Fetch<[TransactionRecord]>> {
        ValueObservation.tracking { db in
            var request = TransactionRecord.order(Column("bookingDate").desc, Column("createdAt").desc).limit(limit)
            if let accountID { request = request.filter(Column("accountID") == accountID) }
            return try request.fetchAll(db)
        }
    }

    // MARK: Sync bookkeeping

    /// Records awaiting upload, for the Sync module.
    public func pendingUploads() throws -> [(type: String, id: UUID, isDeleted: Bool)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT recordType, recordID, isDeleted FROM syncState WHERE needsUpload = 1").map {
                ($0["recordType"], $0["recordID"], $0["isDeleted"])
            }
        }
    }

    func markDirty(_ db: Database, type: String, id: UUID) throws {
        try db.execute(sql: """
            INSERT INTO syncState(recordType, recordID, needsUpload, isDeleted) VALUES (?, ?, 1, 0)
            ON CONFLICT(recordType, recordID) DO UPDATE SET needsUpload = 1, isDeleted = 0
            """, arguments: [type, id])
    }

    func markDeleted(_ db: Database, type: String, id: UUID) throws {
        try db.execute(sql: """
            INSERT INTO syncState(recordType, recordID, needsUpload, isDeleted) VALUES (?, ?, 1, 1)
            ON CONFLICT(recordType, recordID) DO UPDATE SET needsUpload = 1, isDeleted = 1
            """, arguments: [type, id])
    }
}
