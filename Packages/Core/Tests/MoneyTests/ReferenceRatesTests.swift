// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import Money

@Suite struct ReferenceRatesTests {
    let xml = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
      <gesmes:subject>Reference rates</gesmes:subject>
      <Cube>
        <Cube time="2027-07-02">
          <Cube currency="USD" rate="1.0800"/>
          <Cube currency="GBP" rate="0.8500"/>
        </Cube>
        <Cube time="2027-07-01">
          <Cube currency="USD" rate="1.0700"/>
          <Cube currency="GBP" rate="0.8400"/>
        </Cube>
      </Cube>
    </gesmes:Envelope>
    """.utf8)

    @Test func parsesDaysAndCurrencies() throws {
        let rates = try ReferenceRates.parseECB(xml)
        #expect(rates.days.count == 2)
        #expect(rates.latestDay == "2027-07-02")
        #expect(rates.currencyCodes == ["EUR", "GBP", "USD"])
    }

    @Test func usdToEurUsesTheDayOrTheLastBusinessDay() throws {
        let rates = try ReferenceRates.parseECB(xml)
        let friday = try #require(rates.rate(from: .usd, to: .eur, on: "2027-07-01"))
        #expect(friday.day == "2027-07-01")
        #expect(friday.rate == Decimal(string: "0.934579"))
        let weekend = try #require(rates.rate(from: .usd, to: .eur, on: "2027-07-04"))
        #expect(weekend.day == "2027-07-02")
        #expect(weekend.rate == Decimal(string: "0.925926"))
    }

    @Test func crossRatesGoThroughTheEuro() throws {
        let rates = try ReferenceRates.parseECB(xml)
        let usdToGbp = try #require(rates.rate(from: .usd, to: .gbp, on: "2027-07-02"))
        #expect(usdToGbp.rate == Decimal(string: "0.787037"))
        #expect(rates.rate(from: .eur, to: .usd, on: "2027-07-02")?.rate == Decimal(string: "1.08"))
        #expect(rates.rate(from: .eur, to: .eur, on: "2027-07-02")?.rate == 1)
    }

    @Test func noRateBeforeTheTableOrForUnknownCurrencies() throws {
        let rates = try ReferenceRates.parseECB(xml)
        #expect(rates.rate(from: .usd, to: .eur, on: "2027-06-30") == nil)
        #expect(rates.rate(from: Currency(code: "JPY")!, to: .eur, on: "2027-07-02") == nil)
    }

    @Test func rejectsFilesWithoutRates() {
        #expect(throws: ReferenceRates.ParseError.noRates) { try ReferenceRates.parseECB(Data("<html></html>".utf8)) }
    }

    @Test func mergeAndTrim() throws {
        let rates = try ReferenceRates.parseECB(xml)
        let newer = ReferenceRates(days: ["2027-07-05": ["USD": 1.1]])
        let merged = rates.merged(with: newer)
        #expect(merged.latestDay == "2027-07-05")
        #expect(merged.trimmed(toLast: 1).days.keys.sorted() == ["2027-07-05"])
    }
}
