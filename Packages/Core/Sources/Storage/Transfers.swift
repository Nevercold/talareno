// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import GRDB
import Importing
import Money

public enum TransferError: Error, Equatable, Sendable {
    case notPositive, sameAccount, accountNotFound, currencyMismatch
}

/// Moving money between own accounts – e.g. withdrawing cash into the cash account. Both sides are
/// booked with the "Umbuchung" category, so they never count as spending or income, and the net
/// worth stays the same.
extension AppDatabase {
    public static let transferCategoryID = UUID(uuidString: "0A0E2A1A-0001-4000-8000-00000000001E")!
    public static let cashCategoryID = UUID(uuidString: "0A0E2A1A-0001-4000-8000-00000000000C")!

    /// Books a transfer: `amount` (positive) leaves `from` and arrives in `to`. Returns both records.
    @discardableResult
    public func bookTransfer(_ amount: Money, from: UUID, to: UUID, date: BankDate, note: String? = nil) throws -> (out: TransactionRecord, in: TransactionRecord) {
        guard amount.isPositive else { throw TransferError.notPositive }
        guard from != to else { throw TransferError.sameAccount }
        return try writer.write { db in
            guard let source = try Account.fetchOne(db, key: from), let target = try Account.fetchOne(db, key: to) else { throw TransferError.accountNotFound }
            guard source.currencyCode == amount.currency.code, target.currencyCode == amount.currency.code else { throw TransferError.currencyMismatch }
            let out = TransactionRecord(accountID: from, bookingDate: date, amount: try amount.negated(),
                                        counterpartyName: target.name, categoryID: Self.transferCategoryID, note: note)
            let incoming = TransactionRecord(id: Self.mirrorID(of: out.id), accountID: to, bookingDate: date, amount: amount,
                                             counterpartyName: source.name, categoryID: Self.transferCategoryID, note: note)
            for record in [out, incoming] {
                try record.insert(db)
                try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: record.id)
            }
            return (out, incoming)
        }
    }

    /// Turns cash withdrawals from bank accounts (category "Bargeld") into transfers to the cash
    /// account: the withdrawal becomes "Umbuchung" and the cash account receives the amount.
    /// Idempotent – the mirrored booking has an id derived from the withdrawal, so running it again,
    /// or on two devices, never books the cash twice. Returns how many withdrawals were moved.
    @discardableResult
    public func moveCashWithdrawals(into cashAccountID: UUID) throws -> Int {
        try writer.write { db in
            guard let cash = try Account.fetchOne(db, key: cashAccountID), cash.kind == .cash else { return 0 }
            let withdrawals = try TransactionRecord
                .filter(Column("categoryID") == Self.cashCategoryID && Column("amountMinor") < 0
                        && Column("accountID") != cashAccountID && Column("currencyCode") == cash.currencyCode && Column("isPending") == false)
                .fetchAll(db)
            var moved = 0
            for var withdrawal in withdrawals {
                let mirrorID = Self.mirrorID(of: withdrawal.id)
                if try TransactionRecord.fetchOne(db, key: mirrorID) == nil {
                    let source = try Account.fetchOne(db, key: withdrawal.accountID)
                    var mirror = TransactionRecord(id: mirrorID, accountID: cashAccountID, bookingDate: BankDate(year: 2000, month: 1, day: 1)!,
                                                   amount: try withdrawal.amount.negated(), counterpartyName: source?.name,
                                                   categoryID: Self.transferCategoryID, note: withdrawal.counterpartyName)
                    mirror.bookingDate = withdrawal.bookingDate
                    try mirror.insert(db)
                    try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: mirror.id)
                }
                withdrawal.categoryID = Self.transferCategoryID
                try withdrawal.update(db)
                try markDirty(db, type: SyncedRecordType.transaction.rawValue, id: withdrawal.id)
                moved += 1
            }
            return moved
        }
    }

    /// Stable id of the cash-account side of a transfer.
    static func mirrorID(of id: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("talareno-transfer/\(id.uuidString)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // name-based
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
