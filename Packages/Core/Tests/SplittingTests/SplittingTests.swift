// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import Testing
@testable import Splitting

let anna = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
let ben = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
let cara = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!

func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .eur) }

@Suite struct SplitRuleTests {
    @Test func equalSplitKeepsEveryCent() throws {
        let parts = try SplitRule.equal([anna, ben, cara]).parts(of: eur(1000))
        #expect(parts.values.map(\.minorUnits).sorted() == [333, 333, 334])
        #expect(parts.values.reduce(0) { $0 + $1.minorUnits } == 1000)
    }

    @Test func sharesAndPercent() throws {
        let byShares = try SplitRule.shares([anna: 2, ben: 3]).parts(of: eur(5000))
        #expect(byShares[anna] == eur(2000))
        #expect(byShares[ben] == eur(3000))

        let byPercent = try SplitRule.percent([anna: 2500, ben: 7500]).parts(of: eur(1001))
        #expect((byPercent[anna]!.minorUnits + byPercent[ben]!.minorUnits) == 1001)
        #expect(throws: SplitError.percentagesDoNotAddUp) { try SplitRule.percent([anna: 5000]).parts(of: eur(100)) }
    }

    @Test func exactMustAddUp() throws {
        #expect(try SplitRule.exact([anna: 700, ben: 300]).parts(of: eur(1000))[ben] == eur(300))
        #expect(throws: SplitError.self) { try SplitRule.exact([anna: 700, ben: 200]).parts(of: eur(1000)) }
    }

    @Test func zeroWeightMembersGetNothing() throws {
        let parts = try SplitRule.shares([anna: 1, ben: 0]).parts(of: eur(500))
        #expect(parts[anna] == eur(500))
        #expect(parts[ben] == nil)
        #expect(throws: SplitError.noParticipants) { try SplitRule.equal([]).parts(of: eur(1)) }
    }

    @Test func deterministicAcrossCalls() throws {
        let rule = SplitRule.shares([cara: 1, anna: 1, ben: 1])
        let first = try rule.parts(of: eur(100))
        let second = try rule.parts(of: eur(100))
        #expect(first == second)
    }
}

@Suite struct LedgerTests {
    @Test func tripScenario() throws {
        // Anna pays dinner 90 € for all three, Ben pays fuel 60 € for Ben and Cara.
        let expenses = [
            SplitExpense(payer: anna, amount: eur(9000), rule: .equal([anna, ben, cara])),
            SplitExpense(payer: ben, amount: eur(6000), rule: .equal([ben, cara])),
        ]
        let balances = try Ledger.balances(expenses: expenses, settlements: [], currency: .eur)
        #expect(balances[anna] == eur(6000))   // paid 90, owes 30
        #expect(balances[ben] == eur(0))       // paid 60, owes 30 + 30
        #expect(balances[cara] == eur(-6000))  // owes 30 + 30
        #expect(balances.values.reduce(0) { $0 + $1.minorUnits } == 0)

        let transfers = Ledger.settle(balances, currency: .eur)
        #expect(transfers == [Transfer(from: cara, to: anna, amount: eur(6000))])
    }

    @Test func settlementsReduceBalances() throws {
        let expenses = [SplitExpense(payer: anna, amount: eur(3000), rule: .equal([anna, ben]))]
        let balances = try Ledger.balances(expenses: expenses, settlements: [Transfer(from: ben, to: anna, amount: eur(1500))], currency: .eur)
        #expect(balances.values.allSatisfy { $0.isZero })
        #expect(Ledger.settle(balances, currency: .eur).isEmpty)
    }

    @Test func settleUsesAtMostNMinusOneTransfers() throws {
        var generator = SystemRandomNumberGenerator()
        let members = (0..<8).map { _ in UUID() }
        for _ in 0..<200 {
            let expenses = (0..<10).map { _ in
                SplitExpense(payer: members.randomElement(using: &generator)!, amount: eur(Int64.random(in: 1...50_000, using: &generator)),
                             rule: .equal(Array(members.shuffled(using: &generator).prefix(Int.random(in: 1...8, using: &generator)))))
            }
            let balances = try Ledger.balances(expenses: expenses, settlements: [], currency: .eur)
            let transfers = Ledger.settle(balances, currency: .eur)
            #expect(transfers.count <= members.count - 1)
            // Applying the transfers settles everyone exactly.
            let after = try Ledger.balances(expenses: expenses, settlements: transfers, currency: .eur)
            #expect(after.values.allSatisfy { $0.isZero })
        }
    }

    @Test func currencyMismatchIsRejected() {
        #expect(throws: SplitError.currencyMismatch) {
            try Ledger.balances(expenses: [SplitExpense(payer: anna, amount: Money(minorUnits: 1, currency: .usd), rule: .equal([anna]))], settlements: [], currency: .eur)
        }
    }
}

@Suite struct GiroCodeTests {
    @Test func payloadFormat() throws {
        let payload = try GiroCode.payload(name: "Anna Muster", iban: "DE89 3704 0044 0532 0130 00", amount: eur(4250), reference: "Talareno: Mallorca")
        #expect(payload == "BCD\n002\n1\nSCT\n\nAnna Muster\nDE89370400440532013000\nEUR42.50\n\n\nTalareno: Mallorca")
    }

    @Test func validation() {
        #expect(throws: GiroCode.Error.notEuro) { try GiroCode.payload(name: "A", iban: "DE89370400440532013000", amount: Money(minorUnits: 100, currency: .usd), reference: "") }
        #expect(throws: GiroCode.Error.invalidAmount) { try GiroCode.payload(name: "A", iban: "DE89370400440532013000", amount: eur(0), reference: "") }
        #expect(throws: GiroCode.Error.invalidIBAN) { try GiroCode.payload(name: "A", iban: "DE89", amount: eur(1), reference: "") }
        #expect(throws: GiroCode.Error.nameMissing) { try GiroCode.payload(name: " ", iban: "DE89370400440532013000", amount: eur(1), reference: "") }
    }

    @Test func newlinesAreStripped() throws {
        let payload = try GiroCode.payload(name: "Evil\nName", iban: "DE89370400440532013000", amount: eur(1), reference: "a\nb")
        #expect(payload.components(separatedBy: "\n").count == 11)
    }
}
