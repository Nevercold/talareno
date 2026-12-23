// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Testing
@testable import Storage

@Suite struct AccountLinkTests {
    let day = BankDate(year: 2027, month: 3, day: 10)!

    func entry(_ cents: Int64, _ purpose: String) -> ImportedTransaction {
        ImportedTransaction(bookingDate: day, amount: Money(minorUnits: cents, currency: .eur), purpose: purpose)
    }

    @Test func includeInTotalDefaultsOnAndSurvivesOldPayloads() throws {
        let db = try AppDatabase.inMemory()
        var account = Account(name: "Gemeinschaftskonto")
        #expect(account.includeInTotal)
        account.includeInTotal = false
        try db.save(account)
        #expect(try db.accounts().first?.includeInTotal == false)

        // A device without the field syncs a payload without the key.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Account(name: "Alt"))) as! [String: Any]
        json.removeValue(forKey: "includeInTotal")
        let decoded = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.includeInTotal)
    }

    @Test func matchesByHashThenIBAN() throws {
        let db = try AppDatabase.inMemory()
        var hashed = Account(name: "Spaces")
        hashed.bankIdentificationHash = "h1"
        let byIBAN = Account(name: "Giro", iban: "DE89 3704 0044 0532 0130 00")
        try db.save(hashed)
        try db.save(byIBAN)
        #expect(try db.account(identificationHash: "h1", iban: nil)?.id == hashed.id)
        #expect(try db.account(identificationHash: "unknown", iban: "de89370400440532013000")?.id == byIBAN.id)
        #expect(try db.account(identificationHash: nil, iban: nil) == nil)
    }

    @Test func existingAccountsLeaveOutDeletedButKeepArchived() throws {
        let db = try AppDatabase.inMemory()
        let kept = Account(name: "Giro"), deleted = Account(name: "Space")
        var archived = Account(name: "Alt")
        archived.isArchived = true
        for account in [kept, deleted, archived] { try db.save(account) }
        try db.deleteAccount(id: deleted.id)
        #expect(try db.existingAccountIDs(among: [kept.id, deleted.id, archived.id]) == [kept.id, archived.id])

        // Importing into the deleted account is what used to abort the whole bank refresh.
        let error = #expect(throws: (any Error).self) {
            try db.importTransactions([entry(-1_000, "REWE")], into: deleted.id, source: .enableBanking)
        }
        #expect(error.flatMap(AppDatabase.databaseErrorCode) != nil)
    }

    @Test func reassignMovesOnlyMatchingFingerprints() throws {
        let db = try AppDatabase.inMemory()
        let merged = Account(name: "N26")
        let space = Account(name: "Urlaub")
        try db.save(merged)
        try db.save(space)
        let main = entry(-1_000, "REWE"), saving = entry(5_000, "Sparen")
        try db.importTransactions([main, saving], into: merged.id, source: .enableBanking)

        #expect(try db.reassignTransactions(fingerprints: [saving.fingerprint], from: merged.id, to: space.id) == 1)
        #expect(try db.transactions(accountID: merged.id).map(\.fingerprint) == [main.fingerprint])
        // Importing the space afterwards finds the moved booking as a duplicate.
        let summary = try db.importTransactions([saving], into: space.id, source: .enableBanking)
        #expect(summary.inserted == 0 && summary.duplicates == 1)
    }
}

@Suite struct BalanceAlignmentTests {
    @Test func openingBalanceMakesUpForMissingHistory() throws {
        let db = try AppDatabase.inMemory()
        let account = Account(name: "N26")
        try db.save(account)
        let day = BankDate(year: 2027, month: 3, day: 10)!
        try db.importTransactions([
            ImportedTransaction(bookingDate: day, amount: Money(minorUnits: 2_996, currency: .eur), purpose: "in"),
            ImportedTransaction(bookingDate: day, amount: Money(minorUnits: -500, currency: .eur), purpose: "offen", isPending: true),
        ], into: account.id, source: .enableBanking)

        #expect(try db.alignBalance(accountID: account.id, to: Money(minorUnits: 29_729, currency: .eur)))
        #expect(try db.balance(accountID: account.id) == Money(minorUnits: 29_729, currency: .eur))
        #expect(try !db.alignBalance(accountID: account.id, to: Money(minorUnits: 29_729, currency: .eur)))
        #expect(try !db.alignBalance(accountID: account.id, to: Money(minorUnits: 100, currency: .usd)))
    }
}
