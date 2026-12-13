// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

/// A monthly spending limit for one category.
public struct Budget: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var categoryID: UUID
    /// Positive monthly limit in minor units.
    public var amountMinor: Int64
    public var currencyCode: String
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "budget"

    public init(id: UUID = UUID(), categoryID: UUID, limit: Money, now: Date = Date()) {
        self.id = id
        self.categoryID = categoryID
        self.amountMinor = limit.minorUnits.magnitude > UInt64(Int64.max) ? .max : Int64(limit.minorUnits.magnitude)
        self.currencyCode = limit.currency.code
        self.createdAt = now
        self.updatedAt = now
    }

    public var limit: Money {
        Money(minorUnits: amountMinor, currency: Currency(code: currencyCode) ?? .eur)
    }
}

/// Budget with what has been spent in the month so far.
public struct BudgetStatus: Hashable, Sendable, Identifiable {
    public var id: UUID { budget.id }
    public let budget: Budget
    /// Positive amount spent this month (booked expenses in the budget's currency).
    public let spent: Money

    /// 0…∞ – above 1 means over budget.
    public var progress: Double {
        guard budget.amountMinor > 0 else { return spent.isZero ? 0 : 1 }
        return Double(spent.minorUnits) / Double(budget.amountMinor)
    }

    public var remaining: Money {
        (try? budget.limit.subtracting(spent)) ?? budget.limit
    }

    public var isOver: Bool { spent.minorUnits > budget.amountMinor }
}

extension AppDatabase {
    public func budgets() throws -> [Budget] {
        try writer.read { db in try Budget.fetchAll(db) }
    }

    /// Creates or replaces the budget of a category (one budget per category).
    public func setBudget(categoryID: UUID, limit: Money) throws {
        try writer.write { db in
            if var existing = try Budget.filter(Column("categoryID") == categoryID).fetchOne(db) {
                existing.amountMinor = Int64(clamping: limit.minorUnits.magnitude)
                existing.currencyCode = limit.currency.code
                existing.updatedAt = Date()
                try existing.update(db)
                try markDirty(db, type: SyncedRecordType.budget.rawValue, id: existing.id)
            } else {
                let budget = Budget(categoryID: categoryID, limit: limit)
                try budget.insert(db)
                try markDirty(db, type: SyncedRecordType.budget.rawValue, id: budget.id)
            }
        }
    }

    public func deleteBudget(id: UUID) throws {
        try writer.write { db in
            _ = try Budget.deleteOne(db, key: id)
            try markDeleted(db, type: SyncedRecordType.budget.rawValue, id: id)
        }
    }

    /// Budgets with spending for the month containing `day`.
    public func budgetStatus(month day: BankDate) throws -> [BudgetStatus] {
        guard let start = BankDate(year: day.year, month: day.month, day: 1) else { return [] }
        let endDay = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: DateComponents(calendar: Calendar(identifier: .gregorian), year: day.year, month: day.month).date!)?.count ?? 28
        guard let end = BankDate(year: day.year, month: day.month, day: endDay) else { return [] }
        let totals = try totalsByCategory(from: start, to: end)
        return try budgets().map { budget in
            let spentMinor = totals.first { $0.categoryID == budget.categoryID && $0.currencyCode == budget.currencyCode }?.totalMinor ?? 0
            return BudgetStatus(budget: budget, spent: Money(minorUnits: -spentMinor, currency: budget.limit.currency))
        }
    }
}
