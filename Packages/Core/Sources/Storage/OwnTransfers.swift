// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing

/// Recognises transfers between the user's own accounts among uncategorised bookings, so moving money
/// to a savings account or an N26 Space is neither spending nor income.
extension AppDatabase {
    /// Bookings whose counterparty IBAN is one of the user's own accounts.
    /// Run before the categoriser: such a booking is a transfer whatever its purpose says.
    @discardableResult
    public func markTransfersToOwnIBANs() throws -> Int {
        try writer.write { db in
            guard try TransactionCategory.exists(db, key: Self.transferCategoryID) else { return 0 }
            let own = try Row.fetchAll(db, sql: "SELECT id, iban FROM account WHERE iban IS NOT NULL AND iban != ''")
                .reduce(into: [String: UUID]()) { map, row in
                    if let iban = row["iban"] as String? { map[IBAN.normalize(iban)] = row["id"] }
                }
            guard !own.isEmpty else { return 0 }
            let candidates = try TransactionRecord
                .filter(Column("categoryID") == nil && Column("counterpartyIBAN") != nil)
                .fetchAll(db)
            var marked = 0
            for var record in candidates {
                guard let iban = record.counterpartyIBAN, let target = own[IBAN.normalize(iban)], target != record.accountID else { continue }
                record.categoryID = Self.transferCategoryID
                record.updatedAt = Date()
                try record.update(db)
                try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: record.id)
                marked += 1
            }
            return marked
        }
    }

    /// Pairs of uncategorised bookings on two own accounts with the same amount in opposite directions
    /// within `days` days – e.g. "to Space" on the main account and the matching credit on the Space,
    /// where banks often send no IBAN. Each booking is used once; the closest date wins.
    @discardableResult
    public func markMatchingTransferPairs(within days: Int = 3) throws -> Int {
        try writer.write { db in
            guard try TransactionCategory.exists(db, key: Self.transferCategoryID) else { return 0 }
            let open = try TransactionRecord
                .filter(Column("categoryID") == nil && Column("isPending") == false)
                .fetchAll(db)
            var credits: [String: [TransactionRecord]] = [:]
            for record in open where record.amountMinor > 0 {
                credits["\(record.amountMinor)/\(record.currencyCode)", default: []].append(record)
            }
            var used = Set<UUID>()
            var marked = 0
            for debit in open where debit.amountMinor < 0 {
                guard let debitDay = Self.dayNumber(debit.bookingDate),
                      let matches = credits["\(-debit.amountMinor)/\(debit.currencyCode)"]
                else { continue }
                let best = matches
                    .filter { $0.accountID != debit.accountID && !used.contains($0.id) }
                    .compactMap { credit in Self.dayNumber(credit.bookingDate).map { (credit, abs($0 - debitDay)) } }
                    .filter { $0.1 <= days }
                    .min { $0.1 < $1.1 }?.0
                guard let credit = best else { continue }
                used.insert(credit.id)
                for var record in [debit, credit] {
                    record.categoryID = Self.transferCategoryID
                    record.updatedAt = Date()
                    try record.update(db)
                    try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: record.id)
                }
                marked += 2
            }
            return marked
        }
    }

    /// Days since 1970 for a `yyyy-MM-dd` booking date.
    static func dayNumber(_ iso: String) -> Int? {
        let parts = iso.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return Int(date.timeIntervalSince1970 / 86_400)
    }
}
