// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money

/// "Wie viel bleibt bis Monatsende?" – current balance minus the recurring payments still
/// expected before the end of the month (and plus expected recurring income).
public struct MonthEndForecast: Hashable, Sendable {
    public struct Upcoming: Hashable, Sendable {
        public let name: String
        public let date: BankDate
        public let amount: Money
    }

    public let today: BankDate
    public let endOfMonth: BankDate
    public let currentBalance: Money
    public let projectedBalance: Money
    public let upcoming: [Upcoming]

    public static func make(balance: Money, recurring: [RecurringPayment], expectedIncome: [Upcoming] = [], today: BankDate) throws -> MonthEndForecast {
        let end = today.endOfMonth
        var upcoming: [Upcoming] = []

        for payment in recurring where payment.lastAmount.currency == balance.currency {
            var date = payment.nextExpectedDate
            // Payments slightly overdue are still expected this month.
            if date < today, today.days(until: date) >= -payment.cadence.tolerance { date = today }
            while date >= today, date <= end {
                upcoming.append(Upcoming(name: payment.displayName, date: date, amount: payment.lastAmount))
                date = payment.cadence.next(after: date)
            }
        }
        upcoming += expectedIncome.filter { $0.date >= today && $0.date <= end && $0.amount.currency == balance.currency }
        upcoming.sort { $0.date < $1.date }

        let projected = try upcoming.reduce(balance) { try $0.adding($1.amount) }
        return MonthEndForecast(today: today, endOfMonth: end, currentBalance: balance, projectedBalance: projected, upcoming: upcoming)
    }
}
