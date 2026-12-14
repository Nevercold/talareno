// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import Testing
@testable import Splitting

@Suite struct ItemSplitTests {
    let anna = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    let ben = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .eur) }

    @Test func itemsWithoutDifference() throws {
        let rule = try ItemSplit.rule(items: [
            LineItem(name: "Pizza", amount: eur(950), members: [anna]),
            LineItem(name: "Wein", amount: eur(2001), members: [anna, ben]),
        ], total: eur(2951))
        let parts = try rule.parts(of: eur(2951))
        #expect(parts[anna] == eur(950 + 1001))
        #expect(parts[ben] == eur(1000))
    }

    @Test func tipIsSpreadProportionally() throws {
        let rule = try ItemSplit.rule(items: [
            LineItem(name: "Steak", amount: eur(3000), members: [anna]),
            LineItem(name: "Salat", amount: eur(1000), members: [ben]),
        ], total: eur(4400))
        let parts = try rule.parts(of: eur(4400))
        #expect(parts[anna] == eur(3300))
        #expect(parts[ben] == eur(1100))
    }

    @Test func itemWithoutMembersFails() {
        #expect(throws: SplitError.noParticipants) {
            try ItemSplit.rule(items: [LineItem(name: "X", amount: eur(100), members: [])], total: eur(100))
        }
    }
}

@Suite struct TripSummaryTests {
    let anna = UUID()
    let ben = UUID()
    func eur(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .eur) }

    @Test func totalsDaysAndShares() throws {
        let summary = try TripSummary.make([
            .init(title: "Hotel", amount: eur(30000), payer: anna, rule: .equal([anna, ben]), date: "2027-07-01", category: "travel"),
            .init(title: "Essen", amount: eur(6000), payer: ben, rule: .equal([anna, ben]), date: "2027-07-03", category: "food"),
            .init(title: "Eis", amount: eur(600), payer: ben, rule: .exact([ben: 600]), date: "2027-07-03", category: "food"),
        ], currency: .eur)
        #expect(summary.total == eur(36600))
        #expect(summary.days == 3)
        #expect(summary.perDay == eur(12200))
        #expect(summary.biggest?.title == "Hotel")
        #expect(summary.paid[anna] == eur(30000))
        #expect(summary.paid[ben] == eur(6600))
        #expect(summary.consumed[anna] == eur(18000))
        #expect(summary.consumed[ben] == eur(18600))
        #expect(summary.byCategory.first?.key == "travel")
        #expect(summary.byCategory.last?.amount == eur(6600))
    }

    @Test func emptyTrip() throws {
        let summary = try TripSummary.make([], currency: .eur)
        #expect(summary.total == eur(0))
        #expect(summary.days == 0)
        #expect(summary.biggest == nil)
    }
}
