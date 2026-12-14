// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Testing
@testable import Storage

@Suite struct OwnTransferTests {
    func day(_ d: Int) -> BankDate { BankDate(year: 2027, month: 3, day: d)! }
    func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .eur) }

    @Test func counterpartyIBANOfOwnAccountIsATransfer() throws {
        let db = try AppDatabase.inMemory()
        let giro = Account(name: "Giro", iban: "DE89 3704 0044 0532 0130 00")
        let savings = Account(name: "Tagesgeld", kind: .savings, iban: "DE02 1203 0000 0000 2020 51")
        try db.save(giro)
        try db.save(savings)
        try db.importTransactions([
            ImportedTransaction(bookingDate: day(5), amount: eur(-10_000), counterpartyName: "Ich", counterpartyIBAN: "DE02120300000000202051", purpose: "Sparen"),
            ImportedTransaction(bookingDate: day(5), amount: eur(-2_000), counterpartyName: "Fremd", counterpartyIBAN: "DE44500105175407324931", purpose: "Miete"),
        ], into: giro.id, source: .enableBanking)

        #expect(try db.markTransfersToOwnIBANs() == 1)
        let categories = try db.transactions(accountID: giro.id).map(\.categoryID)
        #expect(categories.filter { $0 == AppDatabase.transferCategoryID }.count == 1)
    }

    @Test func matchingPairsAcrossOwnAccounts() throws {
        let db = try AppDatabase.inMemory()
        let main = Account(name: "Hauptkonto")
        let space = Account(name: "Urlaub")
        try db.save(main)
        try db.save(space)
        try db.importTransactions([
            ImportedTransaction(bookingDate: day(10), amount: eur(-5_000), purpose: "To Space"),
            ImportedTransaction(bookingDate: day(10), amount: eur(-5_000), purpose: "REWE"),
        ], into: main.id, source: .enableBanking)
        try db.importTransactions([
            ImportedTransaction(bookingDate: day(11), amount: eur(5_000), purpose: "From Main"),
            ImportedTransaction(bookingDate: day(20), amount: eur(1_000), purpose: "zu spät"),
        ], into: space.id, source: .enableBanking)

        // One credit can only pair with one debit; the second 50 € stays spending.
        #expect(try db.markMatchingTransferPairs() == 2)
        #expect(try db.markMatchingTransferPairs() == 0)
        let spaceCategories = try db.transactions(accountID: space.id).compactMap(\.categoryID)
        #expect(spaceCategories == [AppDatabase.transferCategoryID])
    }

    @Test func contractSettingHasOneIDPerPayee() throws {
        let db = try AppDatabase.inMemory()
        try db.save(ContractSetting(payeeKey: "name:netflix", name: "Netflix Familie"))
        try db.save(ContractSetting(payeeKey: "name:netflix", isHidden: true))
        let settings = try db.contractSettings()
        #expect(settings.count == 1)
        #expect(settings["name:netflix"]?.isHidden == true)
        #expect(ContractSetting.id(for: "a") == ContractSetting.id(for: "a"))
    }
}
