// SPDX-License-Identifier: MPL-2.0

import Foundation

/// A fixed conversion rate `1 source = rate target`, stored with each foreign-currency
/// transaction so historic balances never shift when rates change.
public struct ExchangeRate: Hashable, Sendable, Codable {
    public let source: Currency
    public let target: Currency
    public let rate: Decimal
    public let date: Date

    public enum Error: Swift.Error, Equatable {
        case nonPositiveRate
        case wrongSourceCurrency(expected: Currency, got: Currency)
    }

    public init(source: Currency, target: Currency, rate: Decimal, date: Date) throws {
        guard rate > 0 else { throw Error.nonPositiveRate }
        self.init(validatedSource: source, target: target, rate: rate, date: date)
    }

    private init(validatedSource source: Currency, target: Currency, rate: Decimal, date: Date) {
        self.source = source
        self.target = target
        self.rate = rate
        self.date = date
    }

    /// Converts an amount in the source currency, rounding half away from zero.
    public func convert(_ money: Money) throws -> Money {
        guard money.currency == source else {
            throw Error.wrongSourceCurrency(expected: source, got: money.currency)
        }
        return try Money(money.amount * rate, currency: target)
    }

    /// The reverse rate (`1 target = 1/rate source`).
    public var inverted: ExchangeRate {
        // rate > 0 is guaranteed by init, so 1/rate > 0 as well.
        ExchangeRate(validatedSource: target, target: source, rate: 1 / rate, date: date)
    }
}
