// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

/// Full data snapshot for backup/restore (encrypted by the app with `PassphraseCipher`).
/// Receipts files are not included yet (only their metadata stays local).
public struct BackupSnapshot: Codable, Sendable {
    public var formatVersion = 1
    public var createdAt: Date
    public var accounts: [Account]
    public var categories: [TransactionCategory]
    public var transactions: [TransactionRecord]
    public var budgets: [Budget]
    public var savingsGoals: [SavingsGoal]? = nil
    public var contractSettings: [ContractSetting]? = nil
}

extension AppDatabase {
    public func makeBackup() throws -> Data {
        let snapshot = try writer.read { db in
            BackupSnapshot(
                createdAt: Date(),
                accounts: try Account.fetchAll(db),
                categories: try TransactionCategory.fetchAll(db),
                transactions: try TransactionRecord.fetchAll(db),
                budgets: try Budget.fetchAll(db),
                savingsGoals: try SavingsGoal.fetchAll(db),
                contractSettings: try ContractSetting.fetchAll(db)
            )
        }
        return try Self.syncEncoder.encode(snapshot)
    }

    /// Restores a backup by upserting every record (existing data with other ids is kept).
    /// Restored records are marked for upload so other devices receive them.
    @discardableResult
    public func restoreBackup(_ data: Data) throws -> Int {
        let snapshot = try Self.syncDecoder.decode(BackupSnapshot.self, from: data)
        guard snapshot.formatVersion == 1 else { throw DatabaseError(message: "Unbekanntes Backup-Format \(snapshot.formatVersion)") }
        return try writer.write { db in
            var count = 0
            for record in snapshot.accounts { try record.save(db); try markDirty(db, type: SyncedRecordType.account.rawValue, id: record.id); count += 1 }
            for record in snapshot.categories { try record.save(db); try markDirty(db, type: SyncedRecordType.category.rawValue, id: record.id) }
            for record in snapshot.transactions { try record.save(db); try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: record.id); count += 1 }
            for record in snapshot.budgets { try record.save(db); try markDirty(db, type: SyncedRecordType.budget.rawValue, id: record.id) }
            for record in snapshot.savingsGoals ?? [] { try record.save(db); try markDirty(db, type: SyncedRecordType.savingsGoal.rawValue, id: record.id) }
            for record in snapshot.contractSettings ?? [] { try record.save(db); try markDirty(db, type: SyncedRecordType.contractSetting.rawValue, id: record.id) }
            return count
        }
    }

    /// CSV export (semicolon, German number format) for tax advisors and spreadsheets.
    /// Cells starting with `= + - @` or control characters are prefixed with `'` so spreadsheet
    /// apps do not execute them as formulas (CSV injection, OWASP).
    public func exportCSV(from: BankDate? = nil, to: BankDate? = nil) throws -> Data {
        let accounts = Dictionary(uniqueKeysWithValues: try self.accounts(includeArchived: true).map { ($0.id, $0.name) })
        let categories = Dictionary(uniqueKeysWithValues: try self.categories().map { ($0.id, $0.name) })
        var lines = ["Buchungstag;Konto;Empfänger/Auftraggeber;Verwendungszweck;Kategorie;Betrag;Währung;IBAN;Status"]
        for transaction in try transactions(from: from, to: to).reversed() {
            let amount = transaction.amount.amount.formatted(.number.precision(.fractionLength(transaction.amount.currency.minorUnitDigits)).grouping(.never).locale(Locale(identifier: "de_DE")))
            lines.append([
                transaction.bookingDate,
                accounts[transaction.accountID] ?? "",
                transaction.counterpartyName ?? "",
                transaction.purpose ?? "",
                transaction.categoryID.flatMap { categories[$0] } ?? "",
                amount,
                transaction.currencyCode,
                transaction.counterpartyIBAN ?? "",
                transaction.isPending ? "vorgemerkt" : "gebucht",
            ].map(Self.csvCell).joined(separator: ";"))
        }
        // UTF-8 BOM so Excel detects the encoding.
        return Data([0xEF, 0xBB, 0xBF]) + Data(lines.joined(separator: "\r\n").utf8)
    }

    static func csvCell(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if let first = text.unicodeScalars.first, "=+-@\t".unicodeScalars.contains(first) || first.properties.generalCategory == .control {
            // Keep plain negative numbers as numbers.
            if !(first == "-" && Double(text.dropFirst().replacingOccurrences(of: ",", with: ".")) != nil) {
                text = "'" + text
            }
        }
        if text.contains(";") || text.contains("\"") || text.hasPrefix(" ") {
            text = "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return text
    }
}
