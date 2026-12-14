// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import Importing
import Testing
@testable import Storage

@Suite struct TransferTests {
    func setup() throws -> (AppDatabase, Account, Account) {
        let db = try AppDatabase.inMemory()
        let giro = Account(name: "Giro", kind: .checking, openingBalance: 100_000)
        let cash = Account(name: "Bargeld", kind: .cash)
        try db.save(giro)
        try db.save(cash)
        return (db, giro, cash)
    }

    func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .eur) }
    let day = BankDate(year: 2027, month: 3, day: 10)!

    @Test func transferKeepsNetWorthAndIsNotSpending() throws {
        let (db, giro, cash) = try setup()
        try db.bookTransfer(eur(20_000), from: giro.id, to: cash.id, date: day)
        #expect(try db.balance(accountID: giro.id) == eur(80_000))
        #expect(try db.balance(accountID: cash.id) == eur(20_000))
        let totals = try db.totalsByCategory(from: BankDate(year: 2027, month: 3, day: 1)!, to: BankDate(year: 2027, month: 3, day: 31)!)
        #expect(totals.isEmpty)
    }

    @Test func invalidTransfersAreRejected() throws {
        let (db, giro, cash) = try setup()
        #expect(throws: TransferError.notPositive) { try db.bookTransfer(eur(0), from: giro.id, to: cash.id, date: day) }
        #expect(throws: TransferError.sameAccount) { try db.bookTransfer(eur(100), from: giro.id, to: giro.id, date: day) }
        #expect(throws: TransferError.currencyMismatch) {
            try db.bookTransfer(Money(minorUnits: 100, currency: .usd), from: giro.id, to: cash.id, date: day)
        }
    }

    @Test func withdrawalsMoveIntoCashOnceOnly() throws {
        let (db, giro, cash) = try setup()
        let withdrawal = TransactionRecord(accountID: giro.id, bookingDate: day, amount: eur(-5_000), counterpartyName: "Geldautomat",
                                           categoryID: AppDatabase.cashCategoryID)
        try db.save(withdrawal)
        let spentCash = TransactionRecord(accountID: cash.id, bookingDate: day, amount: eur(-1_200), counterpartyName: "Bäcker")
        try db.save(spentCash)

        #expect(try db.moveCashWithdrawals(into: cash.id) == 1)
        #expect(try db.moveCashWithdrawals(into: cash.id) == 0) // idempotent
        #expect(try db.balance(accountID: giro.id) == eur(95_000))
        #expect(try db.balance(accountID: cash.id) == eur(3_800))
        // Only the bakery counts as spending – the withdrawal itself does not.
        let totals = try db.totalsByCategory(from: BankDate(year: 2027, month: 3, day: 1)!, to: BankDate(year: 2027, month: 3, day: 31)!)
        #expect(totals.map(\.totalMinor) == [-1_200])
    }

    @Test func noCashAccountNoChange() throws {
        let (db, giro, _) = try setup()
        #expect(try db.moveCashWithdrawals(into: giro.id) == 0)
    }

    @Test func mirrorIDIsStable() {
        let id = UUID()
        #expect(AppDatabase.mirrorID(of: id) == AppDatabase.mirrorID(of: id))
        #expect(AppDatabase.mirrorID(of: id) != id)
    }
}
