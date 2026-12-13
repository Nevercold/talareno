// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import Money

@Suite struct CurrencyTests {
    @Test func knownCodesAreNormalized() throws {
        let currency = try #require(Currency(code: "eur"))
        #expect(currency.code == "EUR")
        #expect(currency.minorUnitDigits == 2)
    }

    @Test(arguments: [("JPY", 0), ("KWD", 3), ("CHF", 2), ("CLF", 4)])
    func minorUnits(code: String, digits: Int) throws {
        #expect(try #require(Currency(code: code)).minorUnitDigits == digits)
    }

    @Test(arguments: ["", "EU", "EURO", "XYZ", "€€€", "12A"])
    func rejectsUnknownCodes(code: String) {
        #expect(Currency(code: code) == nil)
    }

    @Test func codableAsPlainString() throws {
        let data = try JSONEncoder().encode(Currency.eur)
        #expect(String(decoding: data, as: UTF8.self) == "\"EUR\"")
        #expect(try JSONDecoder().decode(Currency.self, from: data) == .eur)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Currency.self, from: Data("\"XYZ\"".utf8)) }
    }
}

@Suite struct MoneyTests {
    @Test func decimalRoundsHalfAwayFromZero() throws {
        #expect(try Money(Decimal(string: "1.005")!, currency: .eur).minorUnits == 101)
        #expect(try Money(Decimal(string: "-1.005")!, currency: .eur).minorUnits == -101)
        #expect(try Money(Decimal(string: "1.004")!, currency: .eur).minorUnits == 100)
        #expect(try Money(Decimal(string: "1234.5")!, currency: Currency(code: "JPY")!).minorUnits == 1235)
    }

    @Test func amountRoundTrip() throws {
        let money = Money(minorUnits: 1234, currency: .eur)
        #expect(money.amount == Decimal(string: "12.34")!)
        #expect(try Money(money.amount, currency: .eur) == money)
    }

    @Test func arithmetic() throws {
        let a = Money(minorUnits: 1000, currency: .eur)
        let b = Money(minorUnits: 250, currency: .eur)
        #expect(try a.adding(b).minorUnits == 1250)
        #expect(try a.subtracting(b).minorUnits == 750)
        #expect(try b.negated().minorUnits == -250)
        #expect(try a.compare(b) == .orderedDescending)
        #expect(try Money.sum([a, b, b], currency: .eur).minorUnits == 1500)
        #expect(try Money.sum([], currency: .eur).isZero)
    }

    @Test func currencyMismatchThrows() {
        let eur = Money(minorUnits: 100, currency: .eur)
        let usd = Money(minorUnits: 100, currency: .usd)
        #expect(throws: MoneyError.currencyMismatch(.eur, .usd)) { try eur.adding(usd) }
    }

    @Test func overflowThrows() {
        let max = Money(minorUnits: .max, currency: .eur)
        #expect(throws: MoneyError.overflow) { try max.adding(Money(minorUnits: 1, currency: .eur)) }
        #expect(throws: MoneyError.overflow) { try Money(minorUnits: .min, currency: .eur).negated() }
    }

    @Test func splitDistributesRemainder() throws {
        let parts = try Money(minorUnits: 1000, currency: .eur).split(into: 3)
        #expect(parts.map(\.minorUnits) == [334, 333, 333])
    }

    @Test func splitNegative() throws {
        let parts = try Money(minorUnits: -1000, currency: .eur).split(into: 3)
        #expect(parts.map(\.minorUnits) == [-334, -333, -333])
    }

    @Test func allocateByRatiosSumsExactly() throws {
        let total = Money(minorUnits: 10_001, currency: .eur)
        let parts = try total.allocate([3, 0, 7])
        #expect(parts.map(\.minorUnits) == [3000, 0, 7001])
        #expect(try Money.sum(parts, currency: .eur) == total)
    }

    @Test func allocateLargeAmountsDoNotOverflow() throws {
        let total = Money(minorUnits: .max - 1, currency: .eur)
        let parts = try total.allocate([.max / 2, .max / 2])
        #expect(try Money.sum(parts, currency: .eur) == total)
    }

    @Test(arguments: [[], [0, 0], [1, -1]] as [[Int64]])
    func allocateRejectsInvalidRatios(ratios: [Int64]) {
        #expect(throws: MoneyError.invalidRatios) { try Money(minorUnits: 100, currency: .eur).allocate(ratios) }
    }

    @Test func allocationPropertyHoldsForManyInputs() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let amount = Int64.random(in: -1_000_000_000...1_000_000_000, using: &generator)
            let ratios = (0..<Int.random(in: 1...12, using: &generator)).map { _ in Int64.random(in: 0...1000, using: &generator) }
            guard ratios.contains(where: { $0 > 0 }) else { continue }
            let total = Money(minorUnits: amount, currency: .eur)
            let parts = try total.allocate(ratios)
            #expect(try Money.sum(parts, currency: .eur) == total)
            for (part, ratio) in zip(parts, ratios) where ratio == 0 { #expect(part.isZero) }
        }
    }

    @Test func formatting() {
        let text = Money(minorUnits: 123_456, currency: .eur).formatted(locale: Locale(identifier: "de_DE"))
        #expect(text.contains("1.234,56"))
        #expect(text.contains("€"))
    }
}

@Suite struct ExchangeRateTests {
    let date = Date(timeIntervalSince1970: 0)

    @Test func convertRounds() throws {
        let rate = try ExchangeRate(source: .usd, target: .eur, rate: Decimal(string: "0.9137")!, date: date)
        let converted = try rate.convert(Money(minorUnits: 1999, currency: .usd))
        #expect(converted == Money(minorUnits: 1826, currency: .eur)) // 19.99 × 0.9137 = 18.2649 → 18.26
    }

    @Test func rejectsWrongCurrencyAndNonPositiveRate() throws {
        #expect(throws: ExchangeRate.Error.nonPositiveRate) {
            try ExchangeRate(source: .usd, target: .eur, rate: 0, date: date)
        }
        let rate = try ExchangeRate(source: .usd, target: .eur, rate: 1, date: date)
        #expect(throws: ExchangeRate.Error.self) { try rate.convert(Money(minorUnits: 1, currency: .chf)) }
    }

    @Test func inverted() throws {
        let rate = try ExchangeRate(source: .usd, target: .eur, rate: 2, date: date)
        #expect(rate.inverted.source == .eur)
        #expect(rate.inverted.rate == Decimal(string: "0.5")!)
    }
}
