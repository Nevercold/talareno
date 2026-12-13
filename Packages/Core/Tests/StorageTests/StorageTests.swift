// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Testing
@testable import Storage

@Suite struct StorageTests {
    let db: AppDatabase
    let account: Account

    init() throws {
        db = try AppDatabase.inMemory()
        account = Account(name: "Girokonto", iban: "DE89 3704 0044 0532 0130 00", openingBalance: 100_000)
        try db.save(account)
    }

    func day(_ text: String) -> BankDate {
        let parts = text.split(separator: "-").map { Int($0)! }
        return BankDate(year: parts[0], month: parts[1], day: parts[2])!
    }

    func imported(_ date: String, _ cents: Int64, _ purpose: String, pending: Bool = false) -> ImportedTransaction {
        ImportedTransaction(bookingDate: day(date), amount: Money(minorUnits: cents, currency: .eur), counterpartyName: "X", purpose: purpose, isPending: pending)
    }

    @Test func defaultCategoriesAreSeeded() throws {
        let categories = try db.categories()
        #expect(categories.count == DefaultCategories.all.count)
        #expect(categories.contains { $0.systemKey == "groceries" && $0.name == "Lebensmittel" })
    }

    @Test func accountIsStoredWithNormalizedIBAN() throws {
        let accounts = try db.accounts()
        #expect(accounts.count == 1)
        #expect(accounts[0].iban == "DE89370400440532013000")
    }

    @Test func importDeduplicates() throws {
        let first = try db.importTransactions([imported("2026-12-01", -1000, "A"), imported("2026-12-02", -2000, "B")], into: account.id, source: .csv)
        #expect(first == ImportSummary(inserted: 2, duplicates: 0, replacedPending: 0))

        let second = try db.importTransactions([imported("2026-12-02", -2000, "B"), imported("2026-12-03", -3000, "C")], into: account.id, source: .csv)
        #expect(second == ImportSummary(inserted: 1, duplicates: 1, replacedPending: 0))
        #expect(try db.transactions(accountID: account.id).map(\.purpose) == ["C", "B", "A"])
    }

    @Test func pendingEntriesAreReplaced() throws {
        _ = try db.importTransactions([imported("2026-12-05", -999, "Shop", pending: true)], into: account.id, source: .enableBanking)
        let summary = try db.importTransactions([imported("2026-12-05", -1099, "Shop final")], into: account.id, source: .enableBanking)
        #expect(summary.replacedPending == 1)
        let all = try db.transactions(accountID: account.id)
        #expect(all.count == 1)
        #expect(all[0].amountMinor == -1099)
        #expect(!all[0].isPending)
    }

    @Test func balanceIncludesOpeningBalance() throws {
        _ = try db.importTransactions([imported("2026-12-01", -25_000, "Miete"), imported("2026-12-02", 300_000, "Gehalt"), imported("2026-12-03", -500, "Pending", pending: true)], into: account.id, source: .csv)
        #expect(try db.balance(accountID: account.id) == Money(minorUnits: 375_000, currency: .eur))
        #expect(try db.balance(accountID: account.id, includePending: true) == Money(minorUnits: 374_500, currency: .eur))
    }

    @Test func totalsByCategory() throws {
        _ = try db.importTransactions([imported("2026-11-30", -100, "alt"), imported("2026-12-01", -1000, "a"), imported("2026-12-02", -2000, "b"), imported("2026-12-03", 5000, "in")], into: account.id, source: .csv)
        let groceries = try #require(DefaultCategories.id("groceries"))
        let december = try db.transactions(accountID: account.id, from: day("2026-12-01"), to: day("2026-12-31"))
        try db.setCategory(groceries, forTransaction: try #require(december.first { $0.purpose == "a" }).id)

        let totals = try db.totalsByCategory(from: day("2026-12-01"), to: day("2026-12-31"))
        #expect(totals.first { $0.categoryID == groceries }?.totalMinor == -1000)
        #expect(totals.first { $0.categoryID == nil }?.totalMinor == -2000)
        #expect(totals.reduce(0) { $0 + $1.count } == 2)
    }

    @Test func writesAreTrackedForSync() throws {
        let tx = TransactionRecord(accountID: account.id, bookingDate: day("2026-12-01"), amount: Money(minorUnits: -500, currency: .eur), purpose: "Kaffee")
        try db.save(tx)
        try db.deleteTransaction(id: tx.id)
        let pending = try db.pendingUploads()
        #expect(pending.contains { $0.type == "Account" && $0.id == account.id && !$0.isDeleted })
        #expect(pending.contains { $0.type == "Transaction" && $0.id == tx.id && $0.isDeleted })
    }

    @Test func deletingAccountCascades() throws {
        _ = try db.importTransactions([imported("2026-12-01", -1000, "A")], into: account.id, source: .csv)
        try db.deleteAccount(id: account.id)
        #expect(try db.transactions().isEmpty)
        #expect(try db.pendingUploads().filter { $0.isDeleted }.count == 2)
    }

    @Test func onDiskDatabase() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "talareno-test-\(UUID().uuidString)/db.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let disk = try AppDatabase.onDisk(at: url)
        try disk.save(Account(name: "Bar"))
        #expect(try AppDatabase.onDisk(at: url).accounts().map(\.name) == ["Bar"])
    }
}

@Suite struct BudgetTests {
    @Test func budgetProgress() throws {
        let db = try AppDatabase.inMemory()
        let account = Account(name: "Giro")
        try db.save(account)
        let groceries = try #require(DefaultCategories.id("groceries"))
        try db.setBudget(categoryID: groceries, limit: Money(minorUnits: 40_000, currency: .eur))
        try db.setBudget(categoryID: groceries, limit: Money(minorUnits: 30_000, currency: .eur)) // replaces
        #expect(try db.budgets().count == 1)

        let december = BankDate(year: 2026, month: 12, day: 10)!
        _ = try db.importTransactions([
            ImportedTransaction(bookingDate: december, amount: Money(minorUnits: -12_000, currency: .eur), purpose: "REWE"),
            ImportedTransaction(bookingDate: BankDate(year: 2026, month: 11, day: 30)!, amount: Money(minorUnits: -99_000, currency: .eur), purpose: "alt"),
        ], into: account.id, source: .csv)
        for transaction in try db.transactions() { try db.setCategory(groceries, forTransaction: transaction.id) }

        let status = try #require(try db.budgetStatus(month: december).first)
        #expect(status.spent == Money(minorUnits: 12_000, currency: .eur))
        #expect(status.remaining == Money(minorUnits: 18_000, currency: .eur))
        #expect(abs(status.progress - 0.4) < 0.0001)
        #expect(!status.isOver)
        #expect(try db.pendingUploads().contains { $0.type == "Budget" })
    }
}

@Suite struct ReceiptStoreTests {
    @Test func addListDeleteReceipt() throws {
        let db = try AppDatabase.inMemory()
        let account = Account(name: "Giro")
        try db.save(account)
        let transaction = TransactionRecord(accountID: account.id, bookingDate: BankDate(year: 2026, month: 12, day: 1)!, amount: Money(minorUnits: -747, currency: .eur))
        try db.save(transaction)

        let directory = FileManager.default.temporaryDirectory.appending(path: "receipts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ReceiptFileStore(directory: directory)

        let receipt = try db.addReceipt(data: Data("img".utf8), thumbnail: Data("t".utf8), contentType: "public.heic", transactionID: transaction.id, recognizedText: "REWE SUMME 7,47", files: files)
        #expect(try db.receipts(forTransaction: transaction.id).map(\.id) == [receipt.id])
        #expect(try files.data(for: receipt.id) == Data("img".utf8))
        #expect(try db.receiptCounts()[transaction.id] == 1)
        #expect(try db.searchReceipts("REWE").count == 1)

        try db.deleteTransaction(id: transaction.id)
        #expect(try db.receipts(forTransaction: transaction.id).isEmpty) // detached, not deleted
        try db.deleteReceipt(receipt.id, files: files)
        #expect(!FileManager.default.fileExists(atPath: files.url(for: receipt.id).path))
    }
}

@Suite struct BackupAndExportTests {
    @Test func backupRoundTrip() throws {
        let source = try AppDatabase.inMemory()
        let account = Account(name: "Giro")
        try source.save(account)
        _ = try source.importTransactions([ImportedTransaction(bookingDate: BankDate(year: 2026, month: 12, day: 1)!, amount: Money(minorUnits: -500, currency: .eur), purpose: "Kaffee")], into: account.id, source: .csv)
        let backup = try source.makeBackup()

        let target = try AppDatabase.inMemory()
        #expect(try target.restoreBackup(backup) == 2)
        #expect(try target.accounts().map(\.name) == ["Giro"])
        #expect(try target.transactions().first?.purpose == "Kaffee")
        #expect(try target.pendingUploads().contains { $0.type == "Transaction" })
    }

    @Test func csvExportEscapesFormulas() throws {
        let db = try AppDatabase.inMemory()
        let account = Account(name: "Giro")
        try db.save(account)
        _ = try db.importTransactions([
            ImportedTransaction(bookingDate: BankDate(year: 2026, month: 12, day: 1)!, amount: Money(minorUnits: -123_456, currency: .eur), counterpartyName: "=HYPERLINK(\"http://evil\")", purpose: "a;b"),
        ], into: account.id, source: .csv)
        let text = String(decoding: try db.exportCSV().dropFirst(3), as: UTF8.self)
        let row = try #require(text.components(separatedBy: "\r\n").last)
        #expect(row.contains("\"'=HYPERLINK(\"\"http://evil\"\")\""))
        #expect(row.contains("\"a;b\""))
        #expect(row.contains(";-1234,56;EUR;"))
    }

    @Test(arguments: [("=1+1", "'=1+1"), ("-12,50", "-12,50"), ("-cmd", "'-cmd"), ("@SUM", "'@SUM"), ("normal", "normal")])
    func csvCells(input: String, expected: String) {
        #expect(AppDatabase.csvCell(input) == expected)
    }
}
