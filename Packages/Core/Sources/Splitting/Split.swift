// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

public typealias MemberID = UUID

public enum SplitError: Error, Equatable, Sendable {
    case noParticipants
    case amountsDoNotAddUp(expected: Money, got: Money)
    case percentagesDoNotAddUp
    case negativeShare
    case currencyMismatch
}

/// How an expense is divided among group members.
public enum SplitRule: Codable, Hashable, Sendable {
    /// Everyone pays the same (remainder cents go to the first members in order).
    case equal([MemberID])
    /// Weighted by integer shares, e.g. 2 nights vs. 3 nights.
    case shares([MemberID: Int64])
    /// Fixed amounts in minor units; must add up to the total.
    case exact([MemberID: Int64])
    /// Percentages in basis points (10 000 = 100 %); must add up to 100 %.
    case percent([MemberID: Int64])

    /// Each member's part of `total`. The parts always add up exactly to `total`.
    public func parts(of total: Money) throws -> [MemberID: Money] {
        switch self {
        case let .equal(members):
            guard !members.isEmpty else { throw SplitError.noParticipants }
            return Dictionary(uniqueKeysWithValues: zip(members, try total.split(into: members.count)))

        case let .shares(weights):
            return try weighted(weights, total: total)

        case let .percent(basisPoints):
            guard basisPoints.values.reduce(0, +) == 10_000 else { throw SplitError.percentagesDoNotAddUp }
            return try weighted(basisPoints, total: total)

        case let .exact(amounts):
            guard !amounts.isEmpty else { throw SplitError.noParticipants }
            guard amounts.values.allSatisfy({ $0 >= 0 }) || total.isNegative else { throw SplitError.negativeShare }
            let sum = amounts.values.reduce(Int64(0), +)
            guard sum == total.minorUnits else {
                throw SplitError.amountsDoNotAddUp(expected: total, got: Money(minorUnits: sum, currency: total.currency))
            }
            return amounts.mapValues { Money(minorUnits: $0, currency: total.currency) }
        }
    }

    public var members: Set<MemberID> {
        switch self {
        case let .equal(ids): Set(ids)
        case let .shares(map), let .exact(map), let .percent(map): Set(map.keys)
        }
    }

    private func weighted(_ weights: [MemberID: Int64], total: Money) throws -> [MemberID: Money] {
        let filtered = weights.filter { $0.value > 0 }
        guard !filtered.isEmpty else { throw SplitError.noParticipants }
        guard weights.values.allSatisfy({ $0 >= 0 }) else { throw SplitError.negativeShare }
        // Deterministic order so every device computes the same cents.
        let ordered = filtered.sorted { $0.key.uuidString < $1.key.uuidString }
        let parts = try total.allocate(ordered.map(\.value))
        return Dictionary(uniqueKeysWithValues: zip(ordered.map(\.key), parts))
    }
}

/// An expense paid by one member and split among several.
public struct SplitExpense: Hashable, Sendable {
    public let payer: MemberID
    /// Amount in the group currency (already converted for foreign-currency expenses).
    public let amount: Money
    public let rule: SplitRule

    public init(payer: MemberID, amount: Money, rule: SplitRule) {
        self.payer = payer
        self.amount = amount
        self.rule = rule
    }
}

/// A payment between two members to settle up.
public struct Transfer: Hashable, Sendable {
    public let from: MemberID
    public let to: MemberID
    public let amount: Money

    public init(from: MemberID, to: MemberID, amount: Money) {
        self.from = from
        self.to = to
        self.amount = amount
    }
}

public enum Ledger {
    /// Net balance per member in the group currency: positive = gets money back, negative = owes.
    /// Recorded settlements count like payments from `from` to `to`.
    public static func balances(expenses: [SplitExpense], settlements: [Transfer], currency: Currency) throws -> [MemberID: Money] {
        var minor: [MemberID: Int64] = [:]
        for expense in expenses {
            guard expense.amount.currency == currency else { throw SplitError.currencyMismatch }
            minor[expense.payer, default: 0] += expense.amount.minorUnits
            for (member, part) in try expense.rule.parts(of: expense.amount) {
                minor[member, default: 0] -= part.minorUnits
            }
        }
        for settlement in settlements {
            guard settlement.amount.currency == currency else { throw SplitError.currencyMismatch }
            minor[settlement.from, default: 0] += settlement.amount.minorUnits
            minor[settlement.to, default: 0] -= settlement.amount.minorUnits
        }
        return minor.mapValues { Money(minorUnits: $0, currency: currency) }
    }

    /// Payments that settle all balances with few transfers: repeatedly match the largest debtor
    /// with the largest creditor. Yields at most n − 1 transfers and is deterministic (ties by id).
    public static func settle(_ balances: [MemberID: Money], currency: Currency) -> [Transfer] {
        var debtors = balances.filter { $0.value.minorUnits < 0 }.map { (id: $0.key, amount: -$0.value.minorUnits) }
        var creditors = balances.filter { $0.value.minorUnits > 0 }.map { (id: $0.key, amount: $0.value.minorUnits) }
        var transfers: [Transfer] = []

        func sort(_ list: inout [(id: MemberID, amount: Int64)]) {
            list.sort { $0.amount != $1.amount ? $0.amount > $1.amount : $0.id.uuidString < $1.id.uuidString }
        }

        while true {
            sort(&debtors)
            sort(&creditors)
            guard var debtor = debtors.first, var creditor = creditors.first else { break }
            let amount = min(debtor.amount, creditor.amount)
            transfers.append(Transfer(from: debtor.id, to: creditor.id, amount: Money(minorUnits: amount, currency: currency)))
            debtor.amount -= amount
            creditor.amount -= amount
            debtors[0] = debtor
            creditors[0] = creditor
            debtors.removeAll { $0.amount == 0 }
            creditors.removeAll { $0.amount == 0 }
        }
        return transfers
    }
}
