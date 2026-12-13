// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Built-in categories. `name` is the German default; the app localises via `systemKey`.
/// IDs are fixed so the same category has the same identity on every device before the first sync.
enum DefaultCategories {
    static let all: [TransactionCategory] = [
        make("groceries", "Lebensmittel", .expense, "cart", 0, "0A0E2A1A-0001-4000-8000-000000000001"),
        make("dining", "Restaurant & Café", .expense, "fork.knife", 1, "0A0E2A1A-0001-4000-8000-000000000002"),
        make("housing", "Wohnen", .expense, "house", 2, "0A0E2A1A-0001-4000-8000-000000000003"),
        make("utilities", "Energie & Nebenkosten", .expense, "bolt", 3, "0A0E2A1A-0001-4000-8000-000000000004"),
        make("mobility", "Mobilität", .expense, "car", 4, "0A0E2A1A-0001-4000-8000-000000000005"),
        make("insurance", "Versicherungen", .expense, "shield", 5, "0A0E2A1A-0001-4000-8000-000000000006"),
        make("subscriptions", "Abos & Verträge", .expense, "repeat", 6, "0A0E2A1A-0001-4000-8000-000000000007"),
        make("health", "Gesundheit", .expense, "cross.case", 7, "0A0E2A1A-0001-4000-8000-000000000008"),
        make("leisure", "Freizeit", .expense, "figure.walk", 8, "0A0E2A1A-0001-4000-8000-000000000009"),
        make("shopping", "Shopping", .expense, "bag", 9, "0A0E2A1A-0001-4000-8000-00000000000A"),
        make("travel", "Reisen", .expense, "airplane", 10, "0A0E2A1A-0001-4000-8000-00000000000B"),
        make("cash", "Bargeld", .expense, "banknote", 11, "0A0E2A1A-0001-4000-8000-00000000000C"),
        make("other", "Sonstiges", .expense, "ellipsis.circle", 12, "0A0E2A1A-0001-4000-8000-00000000000D"),
        make("salary", "Gehalt", .income, "briefcase", 20, "0A0E2A1A-0001-4000-8000-000000000014"),
        make("otherIncome", "Sonstige Einnahmen", .income, "arrow.down.circle", 21, "0A0E2A1A-0001-4000-8000-000000000015"),
        make("transfer", "Umbuchung", .transfer, "arrow.left.arrow.right", 30, "0A0E2A1A-0001-4000-8000-00000000001E"),
    ]

    private static func make(_ key: String, _ name: String, _ kind: TransactionCategory.Kind, _ symbol: String, _ order: Int, _ id: String) -> TransactionCategory {
        TransactionCategory(id: UUID(uuidString: id)!, name: name, systemKey: key, kind: kind, symbol: symbol, sortOrder: order)
    }

    static func id(_ key: String) -> UUID? {
        all.first { $0.systemKey == key }?.id
    }
}
