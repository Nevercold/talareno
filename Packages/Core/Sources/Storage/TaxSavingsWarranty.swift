// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

/// Tax relevance of a booking (German income tax). Only a marker for the yearly export –
/// Talareno does not give tax advice.
public enum TaxTag: String, Codable, Sendable, CaseIterable {
    case werbungskosten
    case handwerker35a
    case haushaltsnah35a
    case spende
    case sonderausgaben
    case aussergewoehnlich

    public var title: String {
        switch self {
        case .werbungskosten: "Werbungskosten"
        case .handwerker35a: "Handwerkerleistung (§ 35a)"
        case .haushaltsnah35a: "Haushaltsnahe Dienstleistung (§ 35a)"
        case .spende: "Spende"
        case .sonderausgaben: "Sonderausgaben"
        case .aussergewoehnlich: "Außergewöhnliche Belastung"
        }
    }
}

/// A savings goal ("Spartopf"), e.g. "Urlaub 2027: 1.500 €".
public struct SavingsGoal: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var name: String
    public var symbol: String
    public var targetMinor: Int64
    public var savedMinor: Int64
    public var currencyCode: String
    /// ISO date `yyyy-MM-dd`.
    public var deadline: String?
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "savingsGoal"

    public init(id: UUID = UUID(), name: String, symbol: String = "banknote", target: Money, saved: Money? = nil, deadline: BankDate? = nil, now: Date = Date()) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.targetMinor = target.minorUnits
        self.savedMinor = saved?.minorUnits ?? 0
        self.currencyCode = target.currency.code
        self.deadline = deadline?.description
        self.createdAt = now
        self.updatedAt = now
    }

    public var currency: Currency { Currency(code: currencyCode) ?? .eur }
    public var target: Money { Money(minorUnits: targetMinor, currency: currency) }
    public var saved: Money { Money(minorUnits: savedMinor, currency: currency) }
    public var progress: Double { targetMinor > 0 ? min(1, Double(savedMinor) / Double(targetMinor)) : 0 }

    /// Monthly amount needed to reach the target by the deadline.
    public func monthlyRate(today: BankDate) -> Money? {
        guard let deadline, let parts = Optional(deadline.split(separator: "-").compactMap { Int($0) }), parts.count == 3 else { return nil }
        let months = (parts[0] - today.year) * 12 + (parts[1] - today.month)
        guard months > 0, targetMinor > savedMinor else { return nil }
        return try? Money(minorUnits: targetMinor - savedMinor, currency: currency).allocate(Array(repeating: 1, count: months)).first
    }
}

/// Net worth from account balances: assets minus liabilities.
public struct NetWorth: Equatable, Sendable {
    public let assets: Money
    public let liabilities: Money
    public var total: Money { (try? assets.subtracting(liabilities)) ?? assets }

    /// Accounts of kind `loan` and `creditCard` count as liabilities (their negative balance),
    /// all others as assets. Only accounts in `currency` are included.
    public static func make(balances: [(kind: Account.Kind, balance: Money)], currency: Currency) -> NetWorth {
        var assets: Int64 = 0
        var liabilities: Int64 = 0
        for (kind, balance) in balances where balance.currency == currency {
            switch kind {
            case .loan, .creditCard:
                liabilities += balance.minorUnits < 0 ? -balance.minorUnits : 0
                assets += balance.minorUnits > 0 ? balance.minorUnits : 0
            default:
                if balance.minorUnits >= 0 { assets += balance.minorUnits } else { liabilities += -balance.minorUnits }
            }
        }
        return NetWorth(assets: Money(minorUnits: assets, currency: currency), liabilities: Money(minorUnits: liabilities, currency: currency))
    }
}

extension AppDatabase {
    // MARK: Tax tags

    public func setTaxTag(_ tag: TaxTag?, forTransaction id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: #"UPDATE "transaction" SET taxTag = ?, updatedAt = ? WHERE id = ?"#, arguments: [tag?.rawValue, Date(), id])
            try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: id)
        }
    }

    /// CSV of all tax-tagged bookings of a year, grouped by tag (for the tax return / advisor).
    public func exportTaxCSV(year: Int) throws -> Data {
        let rows = try writer.read { db in
            try TransactionRecord
                .filter(Column("taxTag") != nil && Column("bookingDate") >= "\(year)-01-01" && Column("bookingDate") <= "\(year)-12-31")
                .order(Column("taxTag"), Column("bookingDate"))
                .fetchAll(db)
        }
        var lines = ["Steuerart;Buchungstag;Empfänger;Verwendungszweck;Betrag;Währung"]
        var totals: [String: Int64] = [:]
        for row in rows {
            let tag = row.taxTag.flatMap(TaxTag.init(rawValue:))?.title ?? ""
            totals[tag, default: 0] += row.amountMinor
            lines.append([tag, row.bookingDate, row.counterpartyName ?? "", row.purpose ?? "", Self.germanAmount(row.amount), row.currencyCode].map(Self.csvCell).joined(separator: ";"))
        }
        lines.append("")
        for (tag, total) in totals.sorted(by: { $0.key < $1.key }) {
            lines.append([("Summe " + tag), "", "", "", Self.germanAmount(Money(minorUnits: total, currency: .eur)), "EUR"].map(Self.csvCell).joined(separator: ";"))
        }
        return Data([0xEF, 0xBB, 0xBF]) + Data(lines.joined(separator: "\r\n").utf8)
    }

    static func germanAmount(_ money: Money) -> String {
        money.amount.formatted(.number.precision(.fractionLength(money.currency.minorUnitDigits)).grouping(.never).locale(Locale(identifier: "de_DE")))
    }

    // MARK: Savings goals

    public func savingsGoals() throws -> [SavingsGoal] {
        try writer.read { db in try SavingsGoal.order(Column("createdAt")).fetchAll(db) }
    }

    public func save(_ goal: SavingsGoal) throws {
        var goal = goal
        try writer.write { db in
            goal.updatedAt = Date()
            try goal.save(db)
            try markDirty(db, type: SyncedRecordType.savingsGoal.rawValue, id: goal.id)
        }
    }

    public func deleteSavingsGoal(id: UUID) throws {
        try writer.write { db in
            _ = try SavingsGoal.deleteOne(db, key: id)
            try markDeleted(db, type: SyncedRecordType.savingsGoal.rawValue, id: id)
        }
    }

    // MARK: Warranty

    public func setWarranty(until date: BankDate?, forReceipt id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE receipt SET warrantyUntil = ? WHERE id = ?", arguments: [date?.description, id])
            try markDirty(db, type: SyncedRecordType.receipt.rawValue, id: id)
        }
    }

    /// Receipts whose warranty ends between `from` and `to` (inclusive).
    public func warrantiesEnding(from: BankDate, to: BankDate) throws -> [ReceiptRecord] {
        try writer.read { db in
            try ReceiptRecord.filter(Column("warrantyUntil") >= from.description && Column("warrantyUntil") <= to.description).fetchAll(db)
        }
    }
}
