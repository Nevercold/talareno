// SPDX-License-Identifier: MPL-2.0

import Foundation

public enum MoneyError: Error, Equatable, Sendable {
    case currencyMismatch(Currency, Currency)
    case overflow
    case invalidRatios
    case notRepresentable
}

/// An exact amount of money: an integer number of minor units (e.g. cents) in one currency.
///
/// Never uses floating point. All arithmetic is checked for overflow and currency mismatches
/// and throws instead of trapping, so malformed imported data cannot crash the app.
public struct Money: Hashable, Sendable, Codable {
    public let minorUnits: Int64
    public let currency: Currency

    public init(minorUnits: Int64, currency: Currency) {
        self.minorUnits = minorUnits
        self.currency = currency
    }

    public static func zero(_ currency: Currency) -> Money {
        Money(minorUnits: 0, currency: currency)
    }

    /// Creates money from a decimal amount in major units, rounding half away from zero
    /// ("kaufmännisch") to the currency's minor units.
    public init(_ amount: Decimal, currency: Currency) throws {
        let scaled = amount * Decimal(currency.minorUnitFactor)
        let rounded = Self.roundHalfAwayFromZero(scaled)
        guard let value = Self.int64(exactly: rounded) else { throw MoneyError.notRepresentable }
        self.init(minorUnits: value, currency: currency)
    }

    /// The amount in major units, e.g. `12.34` for 1234 cents.
    public var amount: Decimal {
        Decimal(minorUnits) / Decimal(currency.minorUnitFactor)
    }

    public var isZero: Bool { minorUnits == 0 }
    public var isNegative: Bool { minorUnits < 0 }
    public var isPositive: Bool { minorUnits > 0 }

    // MARK: Arithmetic

    public func adding(_ other: Money) throws -> Money {
        try requireSameCurrency(other)
        let (sum, overflow) = minorUnits.addingReportingOverflow(other.minorUnits)
        guard !overflow else { throw MoneyError.overflow }
        return Money(minorUnits: sum, currency: currency)
    }

    public func subtracting(_ other: Money) throws -> Money {
        try requireSameCurrency(other)
        let (difference, overflow) = minorUnits.subtractingReportingOverflow(other.minorUnits)
        guard !overflow else { throw MoneyError.overflow }
        return Money(minorUnits: difference, currency: currency)
    }

    public func negated() throws -> Money {
        guard minorUnits != .min else { throw MoneyError.overflow }
        return Money(minorUnits: -minorUnits, currency: currency)
    }

    public func compare(_ other: Money) throws -> ComparisonResult {
        try requireSameCurrency(other)
        if minorUnits < other.minorUnits { return .orderedAscending }
        if minorUnits > other.minorUnits { return .orderedDescending }
        return .orderedSame
    }

    /// Sums amounts of one currency. Returns zero in `currency` for an empty sequence.
    public static func sum(_ amounts: some Sequence<Money>, currency: Currency) throws -> Money {
        try amounts.reduce(.zero(currency)) { try $0.adding($1) }
    }

    // MARK: Allocation

    /// Splits the amount by integer ratios without losing a single minor unit.
    ///
    /// Uses the largest-remainder method: every part gets its floor share, the leftover minor
    /// units go to the parts with the largest remainders (ties: earlier part first). The parts
    /// always add up exactly to the original amount, also for negative amounts.
    ///
    ///     Money(1000 ¢).allocate([1, 1, 1]) → [334 ¢, 333 ¢, 333 ¢]
    public func allocate(_ ratios: [Int64]) throws -> [Money] {
        guard !ratios.isEmpty, ratios.allSatisfy({ $0 >= 0 }) else { throw MoneyError.invalidRatios }
        let total = ratios.reduce(Int64(0)) { partial, ratio in
            let (sum, overflow) = partial.addingReportingOverflow(ratio)
            return overflow ? .max : sum
        }
        guard total > 0, total != .max else { throw MoneyError.invalidRatios }

        let sign: Int64 = minorUnits < 0 ? -1 : 1
        guard minorUnits != .min else { throw MoneyError.overflow }
        let magnitude = minorUnits.magnitude

        var shares: [Int64] = []
        var remainders: [(index: Int, remainder: UInt64)] = []
        shares.reserveCapacity(ratios.count)
        var distributed: UInt64 = 0

        for (index, ratio) in ratios.enumerated() {
            // magnitude * ratio / total, computed in 128 bit to avoid overflow.
            let product = magnitude.multipliedFullWidth(by: UInt64(ratio))
            let (quotient, remainder) = UInt64(total).dividingFullWidth(product)
            shares.append(Int64(quotient))
            remainders.append((index, remainder))
            distributed += quotient
        }

        var leftover = magnitude - distributed
        let order = remainders.sorted { lhs, rhs in
            lhs.remainder != rhs.remainder ? lhs.remainder > rhs.remainder : lhs.index < rhs.index
        }
        for entry in order where leftover > 0 {
            guard ratios[entry.index] > 0 else { continue }
            shares[entry.index] += 1
            leftover -= 1
        }

        return shares.map { Money(minorUnits: $0 * sign, currency: currency) }
    }

    /// Splits the amount into `parts` equal shares (see ``allocate(_:)``).
    public func split(into parts: Int) throws -> [Money] {
        guard parts > 0 else { throw MoneyError.invalidRatios }
        return try allocate(Array(repeating: 1, count: parts))
    }

    // MARK: Formatting

    public func formatted(locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.currency(code: currency.code).locale(locale))
    }

    // MARK: Helpers

    private func requireSameCurrency(_ other: Money) throws {
        guard currency == other.currency else { throw MoneyError.currencyMismatch(currency, other.currency) }
    }

    static func roundHalfAwayFromZero(_ value: Decimal) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, 0, .plain)
        return result
    }

    static func int64(exactly value: Decimal) -> Int64? {
        guard value >= Decimal(Int64.min), value <= Decimal(Int64.max) else { return nil }
        let number = NSDecimalNumber(decimal: value)
        let converted = number.int64Value
        return Decimal(converted) == value ? converted : nil
    }
}

extension Money: CustomStringConvertible {
    public var description: String { "\(amount) \(currency.code)" }
}
