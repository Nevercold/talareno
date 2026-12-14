// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

/// The numbers for a trip review ("Reise-Rückblick"). Computed here, never estimated.
public struct TripSummary: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public let title: String
        public let amount: Money
        public let payer: MemberID
        public let rule: SplitRule
        /// `yyyy-MM-dd`
        public let date: String
        public let category: String?

        public init(title: String, amount: Money, payer: MemberID, rule: SplitRule, date: String, category: String?) {
            self.title = title
            self.amount = amount
            self.payer = payer
            self.rule = rule
            self.date = date
            self.category = category
        }
    }

    public let total: Money
    public let days: Int
    public let perDay: Money
    public let expenseCount: Int
    public let biggest: Entry?
    /// What each member paid out of pocket.
    public let paid: [MemberID: Money]
    /// What each member consumed (their parts of all expenses).
    public let consumed: [MemberID: Money]
    /// Totals per category key (`nil` = without category), largest first.
    public let byCategory: [(key: String?, amount: Money)]
    public let firstDate: String?
    public let lastDate: String?

    public static func == (lhs: TripSummary, rhs: TripSummary) -> Bool {
        lhs.total == rhs.total && lhs.days == rhs.days && lhs.paid == rhs.paid && lhs.consumed == rhs.consumed
            && lhs.byCategory.map(\.key) == rhs.byCategory.map(\.key) && lhs.byCategory.map(\.amount) == rhs.byCategory.map(\.amount)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(total)
        hasher.combine(days)
    }

    public static func make(_ entries: [Entry], currency: Currency) throws -> TripSummary {
        let total = try Money.sum(entries.map(\.amount), currency: currency)
        let dates = entries.map(\.date).sorted()
        let days: Int = {
            guard let first = dates.first.flatMap(day), let last = dates.last.flatMap(day) else { return 0 }
            return (Calendar(identifier: .gregorian).dateComponents([.day], from: first, to: last).day ?? 0) + 1
        }()
        let perDay = days > 0 ? Money(minorUnits: total.minorUnits / Int64(days), currency: currency) : .zero(currency)

        var paid: [MemberID: Money] = [:]
        var consumed: [MemberID: Money] = [:]
        var categories: [String?: Money] = [:]
        for entry in entries {
            paid[entry.payer] = try (paid[entry.payer] ?? .zero(currency)).adding(entry.amount)
            for (member, part) in try entry.rule.parts(of: entry.amount) {
                consumed[member] = try (consumed[member] ?? .zero(currency)).adding(part)
            }
            categories[entry.category] = try (categories[entry.category] ?? .zero(currency)).adding(entry.amount)
        }
        let byCategory = categories.map { (key: $0.key, amount: $0.value) }
            .sorted { $0.amount.minorUnits != $1.amount.minorUnits ? $0.amount.minorUnits > $1.amount.minorUnits : ($0.key ?? "") < ($1.key ?? "") }
        return TripSummary(
            total: total, days: days, perDay: perDay, expenseCount: entries.count,
            biggest: entries.max { $0.amount.minorUnits < $1.amount.minorUnits },
            paid: paid, consumed: consumed, byCategory: byCategory, firstDate: dates.first, lastDate: dates.last
        )
    }

    private static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .gmt, year: parts[0], month: parts[1], day: parts[2]))
    }
}
