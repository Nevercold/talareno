// SPDX-License-Identifier: MPL-2.0

import Foundation
import Storage

extension TransactionCategory {
    /// Built-in categories are stored with their German default name; they are shown in the user's
    /// language unless the user renamed them.
    var displayName: String {
        guard let systemKey, let defaultName = Self.germanDefaults[systemKey], name == defaultName else { return name }
        return switch systemKey {
        case "groceries": String(localized: "Lebensmittel")
        case "dining": String(localized: "Restaurant & Café")
        case "housing": String(localized: "Wohnen")
        case "utilities": String(localized: "Energie & Nebenkosten")
        case "mobility": String(localized: "Mobilität")
        case "insurance": String(localized: "Versicherungen")
        case "subscriptions": String(localized: "Abos & Verträge")
        case "health": String(localized: "Gesundheit")
        case "leisure": String(localized: "Freizeit")
        case "shopping": String(localized: "Shopping")
        case "travel": String(localized: "Reisen")
        case "cash": String(localized: "Bargeld")
        case "other": String(localized: "Sonstiges")
        case "salary": String(localized: "Gehalt")
        case "otherIncome": String(localized: "Sonstige Einnahmen")
        case "transfer": String(localized: "Umbuchung")
        default: name
        }
    }

    private static let germanDefaults: [String: String] = [
        "groceries": "Lebensmittel", "dining": "Restaurant & Café", "housing": "Wohnen", "utilities": "Energie & Nebenkosten",
        "mobility": "Mobilität", "insurance": "Versicherungen", "subscriptions": "Abos & Verträge", "health": "Gesundheit",
        "leisure": "Freizeit", "shopping": "Shopping", "travel": "Reisen", "cash": "Bargeld", "other": "Sonstiges",
        "salary": "Gehalt", "otherIncome": "Sonstige Einnahmen", "transfer": "Umbuchung",
    ]
}
