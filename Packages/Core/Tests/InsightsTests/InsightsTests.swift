// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Testing
@testable import Insights

func day(_ text: String) -> BankDate {
    let parts = text.split(separator: "-").map { Int($0)! }
    return BankDate(year: parts[0], month: parts[1], day: parts[2])!
}

func tx(_ date: String, _ cents: Int64, _ payee: String?, purpose: String? = nil, iban: String? = nil, category: String? = nil) -> InsightTransaction {
    InsightTransaction(date: day(date), amount: Money(minorUnits: cents, currency: .eur), counterparty: payee, counterpartyIBAN: iban, purpose: purpose, categoryKey: category)
}

@Suite struct NormalizationTests {
    @Test func payeeNormalization() {
        #expect(Normalization.payee("REWE Markt GmbH 1234") == "rewe markt")
        #expect(Normalization.payee("Rewe Markt") == "rewe markt")
        #expect(Normalization.payee("Bäckerei Müller e.V.") == "backerei muller e v")
        #expect(Normalization.payee("  ") == nil)
    }

    @Test func dateHelpers() {
        #expect(day("2026-02-10").endOfMonth == day("2026-02-28"))
        #expect(day("2028-02-10").endOfMonth == day("2028-02-29"))
        #expect(day("2026-01-31").adding(months: 1) == day("2026-02-28"))
        #expect(day("2026-12-30").days(until: day("2027-01-02")) == 3)
    }
}

@Suite struct CategorizerTests {
    @Test func keywords() {
        let categorizer = Categorizer()
        #expect(categorizer.suggest(for: tx("2026-12-01", -2345, "REWE Markt GmbH"))?.categoryKey == "groceries")
        #expect(categorizer.suggest(for: tx("2026-12-01", -1299, "NETFLIX.COM"))?.categoryKey == "subscriptions")
        #expect(categorizer.suggest(for: tx("2026-12-01", 325_000, "Beispiel GmbH", purpose: "Gehalt 12/2026"))?.categoryKey == "salary")
        #expect(categorizer.suggest(for: tx("2026-12-01", -9000, "Stadtwerke München"))?.categoryKey == "utilities")
    }

    @Test func keywordsRespectWordBoundariesAndDirection() {
        let categorizer = Categorizer()
        // "gas" must not match "Gastronomie", "lohn" must not match "Belohnung".
        #expect(categorizer.suggest(for: tx("2026-12-01", -500, "Gastronomie Huber"))?.categoryKey != "utilities")
        #expect(categorizer.suggest(for: tx("2026-12-01", -500, "Shop", purpose: "Belohnung"))?.categoryKey == nil)
        // Outgoing money with "Gehalt" in the text is not income.
        #expect(categorizer.suggest(for: tx("2026-12-01", -500, "Mitarbeiter", purpose: "Gehalt Vorschuss"))?.categoryKey != "salary")
    }

    @Test func learnedBeatsKeywords() {
        let history = (1...3).map { tx("2026-1\($0 % 3)-0\($0)", -2000, "REWE Markt", category: "dining") }
        let categorizer = Categorizer(history: history)
        let suggestion = categorizer.suggest(for: tx("2026-12-01", -2345, "REWE Markt GmbH"))
        #expect(suggestion?.categoryKey == "dining")
        #expect(suggestion?.reason == .learned(occurrences: 3))
    }

    @Test func rulesBeatEverything() {
        let history = [tx("2026-11-01", -2000, "REWE", category: "dining")]
        let categorizer = Categorizer(rules: [.init(match: .payeeContains("rewe"), categoryKey: "shopping")], history: history)
        let suggestion = categorizer.suggest(for: tx("2026-12-01", -2345, "REWE"))
        #expect(suggestion?.categoryKey == "shopping")
        #expect(suggestion?.confidence == 1)
    }

    @Test func unknownStaysUncategorized() {
        #expect(Categorizer().suggest(for: tx("2026-12-01", -100, "Xyzzy Ltd")) == nil)
    }
}

@Suite struct RecurringDetectorTests {
    @Test func monthlySubscriptionWithPriceIncrease() throws {
        let transactions = [
            tx("2026-08-15", -1299, "Netflix"),
            tx("2026-09-15", -1299, "NETFLIX"),
            tx("2026-10-15", -1299, "Netflix"),
            tx("2026-11-16", -1399, "Netflix"),
            tx("2026-11-20", -4500, "Restaurant Zufall"),
        ]
        let found = RecurringDetector.detect(in: transactions, asOf: day("2026-12-01"))
        #expect(found.count == 1)
        let netflix = try #require(found.first)
        #expect(netflix.cadence == .monthly)
        #expect(netflix.occurrences == 4)
        #expect(netflix.nextExpectedDate == day("2026-12-16"))
        #expect(netflix.priceIncrease == Money(minorUnits: 100, currency: .eur))
        #expect(netflix.monthlyCost == Money(minorUnits: -1399, currency: .eur))
    }

    @Test func yearlyInsuranceByIBAN() throws {
        let iban = "DE02120300000000202051"
        let found = RecurringDetector.detect(in: [
            tx("2025-01-02", -35_000, "Versicherung A", iban: iban),
            tx("2026-01-03", -36_000, "Versicherung AG", iban: iban),
        ], asOf: day("2026-06-01"))
        #expect(found.first?.cadence == .yearly)
        #expect(found.first?.monthlyCost == Money(minorUnits: -3000, currency: .eur))
    }

    @Test func irregularOrStaleIsIgnored() {
        let irregular = [tx("2026-01-01", -1000, "Shop"), tx("2026-01-20", -1000, "Shop"), tx("2026-03-02", -1000, "Shop")]
        #expect(RecurringDetector.detect(in: irregular, asOf: day("2026-03-10")).isEmpty)

        let ended = [tx("2025-01-05", -999, "Gym"), tx("2025-02-05", -999, "Gym"), tx("2025-03-05", -999, "Gym")]
        #expect(RecurringDetector.detect(in: ended, asOf: day("2026-12-01")).isEmpty)
    }

    @Test func varyingAmountsAreNotAContract() {
        let groceries = [tx("2026-09-01", -2000, "Rewe"), tx("2026-10-01", -9000, "Rewe"), tx("2026-11-01", -3500, "Rewe")]
        #expect(RecurringDetector.detect(in: groceries, asOf: day("2026-11-10")).isEmpty)
    }
}

@Suite struct DuplicateAndForecastTests {
    @Test func duplicateCharges() {
        let a = tx("2026-12-01", -4999, "Online Shop")
        let b = tx("2026-12-02", -4999, "Online Shop")
        let c = tx("2026-12-20", -4999, "Online Shop")
        let findings = DuplicateChargeDetector.find(in: [a, b, c])
        #expect(findings.count == 1)
        #expect(findings.first?.first == a.id)
        #expect(findings.first?.second == b.id)
    }

    @Test func monthEndForecast() throws {
        let recurring = RecurringDetector.detect(in: [
            tx("2026-09-25", -80_000, "Vermieter"), tx("2026-10-25", -80_000, "Vermieter"), tx("2026-11-25", -80_000, "Vermieter"),
            tx("2026-09-03", -1299, "Netflix"), tx("2026-10-03", -1299, "Netflix"), tx("2026-11-03", -1299, "Netflix"),
        ], asOf: day("2026-12-10"))
        #expect(recurring.count == 2)

        let forecast = try MonthEndForecast.make(
            balance: Money(minorUnits: 150_000, currency: .eur),
            recurring: recurring,
            today: day("2026-12-10")
        )
        // Rent (25th) is still due; Netflix (3rd) is overdue by more than the tolerance → not expected.
        #expect(forecast.upcoming.map(\.name) == ["Vermieter"])
        #expect(forecast.projectedBalance == Money(minorUnits: 70_000, currency: .eur))
        #expect(forecast.endOfMonth == day("2026-12-31"))
    }
}
