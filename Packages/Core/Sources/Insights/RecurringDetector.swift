// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money

/// A payment that repeats on a regular schedule – a contract, subscription or standing order.
public struct RecurringPayment: Hashable, Sendable, Identifiable {
    public enum Cadence: String, Hashable, Sendable, CaseIterable {
        case weekly, monthly, quarterly, halfYearly, yearly

        var nominalDays: Int {
            switch self {
            case .weekly: 7
            case .monthly: 30
            case .quarterly: 91
            case .halfYearly: 182
            case .yearly: 365
            }
        }

        var tolerance: Int {
            switch self {
            case .weekly: 1
            case .monthly: 4
            case .quarterly: 8
            case .halfYearly: 12
            case .yearly: 15
            }
        }

        var minimumOccurrences: Int {
            switch self {
            case .weekly, .monthly: 3
            case .quarterly: 3
            case .halfYearly, .yearly: 2
            }
        }

        func next(after date: BankDate) -> BankDate {
            switch self {
            case .weekly: date.adding(days: 7)
            case .monthly: date.adding(months: 1)
            case .quarterly: date.adding(months: 3)
            case .halfYearly: date.adding(months: 6)
            case .yearly: date.adding(months: 12)
            }
        }

        /// Factor to express the amount per month (for "fixed costs per month").
        var perMonth: Decimal {
            switch self {
            case .weekly: Decimal(52) / 12
            case .monthly: 1
            case .quarterly: Decimal(1) / 3
            case .halfYearly: Decimal(1) / 6
            case .yearly: Decimal(1) / 12
            }
        }
    }

    public var id: String { payeeKey }
    public let payeeKey: String
    /// The payee as it appears in the bookings, or the name the user gave the contract.
    public var displayName: String
    public let cadence: Cadence
    public let lastAmount: Money
    public let previousAmount: Money?
    public let lastDate: BankDate
    public let nextExpectedDate: BankDate
    public let occurrences: Int
    public let transactionIDs: [UUID]

    /// The most recent amount is higher (more negative) than the one before – "Preiserhöhung".
    public var priceIncrease: Money? {
        guard let previousAmount, lastAmount.minorUnits < previousAmount.minorUnits else { return nil }
        return try? previousAmount.subtracting(lastAmount)
    }

    public var monthlyCost: Money? {
        try? Money(lastAmount.amount * cadence.perMonth, currency: lastAmount.currency)
    }
}

public enum RecurringDetector {
    /// Finds recurring outgoing payments.
    ///
    /// A group (same IBAN or same normalised payee) counts as recurring when the gaps between
    /// payments match one cadence within its tolerance and the amounts are stable (each within
    /// 15 % of the median; price changes are allowed but reported).
    public static func detect(in transactions: [InsightTransaction], asOf today: BankDate) -> [RecurringPayment] {
        let outgoing = transactions.filter(\.amount.isNegative)
        let groups = Dictionary(grouping: outgoing) { $0.payeeKey ?? "" }.filter { !$0.key.isEmpty }

        var results: [RecurringPayment] = []
        for (key, group) in groups {
            // One currency per group; ignore mixed ones.
            let currencies = Set(group.map(\.amount.currency))
            guard currencies.count == 1 else { continue }

            let sorted = group.sorted { $0.date < $1.date }
            let byDay = deduplicateSameDay(sorted)
            guard byDay.count >= 2 else { continue }

            let gaps = zip(byDay, byDay.dropFirst()).map { $0.date.days(until: $1.date) }
            guard let cadence = RecurringPayment.Cadence.allCases.first(where: { cadence in
                byDay.count >= cadence.minimumOccurrences
                    && gaps.allSatisfy { abs($0 - cadence.nominalDays) <= cadence.tolerance }
            }) else { continue }

            let amounts = byDay.map(\.amount.minorUnits).sorted()
            let median = amounts[amounts.count / 2]
            guard median != 0, amounts.allSatisfy({ abs(Double($0 - median)) <= abs(Double(median)) * 0.15 }) else { continue }

            let last = byDay[byDay.count - 1]
            let previous = byDay[byDay.count - 2]
            // Stale: expected payment is more than one cycle overdue → contract probably ended.
            let next = cadence.next(after: last.date)
            guard next.adding(days: cadence.tolerance + cadence.nominalDays) >= today else { continue }

            results.append(RecurringPayment(
                payeeKey: key,
                displayName: last.counterparty ?? key,
                cadence: cadence,
                lastAmount: last.amount,
                previousAmount: previous.amount,
                lastDate: last.date,
                nextExpectedDate: next,
                occurrences: byDay.count,
                transactionIDs: sorted.map(\.id)
            ))
        }
        return results.sorted { $0.nextExpectedDate < $1.nextExpectedDate }
    }

    /// Several bookings to the same payee on one day count once (split payments).
    private static func deduplicateSameDay(_ sorted: [InsightTransaction]) -> [InsightTransaction] {
        var result: [InsightTransaction] = []
        for transaction in sorted {
            if let last = result.last, last.date == transaction.date { continue }
            result.append(transaction)
        }
        return result
    }
}

public enum DuplicateChargeDetector {
    public struct Finding: Hashable, Sendable {
        public let first: UUID
        public let second: UUID
        public let amount: Money
        public let payee: String
    }

    /// Same payee, same amount, within `windowDays` – a possible double charge worth a look.
    /// Payees that are known to be recurring at short intervals (e.g. weekly) are skipped by the caller.
    public static func find(in transactions: [InsightTransaction], windowDays: Int = 2, minimumAmount: Int64 = 500) -> [Finding] {
        let candidates = transactions.filter { $0.amount.isNegative && -$0.amount.minorUnits >= minimumAmount }
        let groups = Dictionary(grouping: candidates) { "\($0.payeeKey ?? "")|\($0.amount.minorUnits)|\($0.amount.currency.code)" }
        var findings: [Finding] = []
        for (_, group) in groups where group.count > 1 {
            guard group.first?.payeeKey != nil else { continue }
            let sorted = group.sorted { $0.date < $1.date }
            for (a, b) in zip(sorted, sorted.dropFirst()) where a.date.days(until: b.date) <= windowDays {
                findings.append(Finding(first: a.id, second: b.id, amount: a.amount, payee: a.counterparty ?? ""))
            }
        }
        return findings
    }
}
