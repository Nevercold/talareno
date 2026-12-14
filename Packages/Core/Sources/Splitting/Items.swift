// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

/// One position of a receipt, shared by some members ("Pizza – Anna", "Wein – Anna, Ben").
public struct LineItem: Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var amount: Money
    public var members: [MemberID]

    public init(id: UUID = UUID(), name: String, amount: Money, members: [MemberID]) {
        self.id = id
        self.name = name
        self.amount = amount
        self.members = members
    }
}

public enum ItemSplit {
    /// Turns receipt positions into exact amounts per member. Each position is split equally among its
    /// members; the difference to the paid total (tip, discount, a forgotten position) is spread in
    /// proportion to what everyone had. The result always adds up to `total` exactly.
    public static func rule(items: [LineItem], total: Money) throws -> SplitRule {
        var perMember: [MemberID: Int64] = [:]
        for item in items {
            guard !item.members.isEmpty else { throw SplitError.noParticipants }
            let members = item.members.sorted { $0.uuidString < $1.uuidString }
            for (member, part) in zip(members, try item.amount.split(into: members.count)) {
                perMember[member, default: 0] += part.minorUnits
            }
        }
        guard !perMember.isEmpty else { throw SplitError.noParticipants }
        let itemsTotal = perMember.values.reduce(0, +)
        let difference = total.minorUnits - itemsTotal
        if difference != 0 {
            let ordered = perMember.sorted { $0.key.uuidString < $1.key.uuidString }
            // Weights must be positive; if every position is zero, spread equally.
            let weights = ordered.map { max($0.value, 0) }.allSatisfy({ $0 == 0 }) ? ordered.map { _ in Int64(1) } : ordered.map { max($0.value, 0) }
            let parts = try Money(minorUnits: difference, currency: total.currency).allocate(weights)
            for ((member, _), part) in zip(ordered, parts) { perMember[member, default: 0] += part.minorUnits }
        }
        return .exact(perMember)
    }
}
