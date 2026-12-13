// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Suggests a category for a transaction. Runs fully on device.
///
/// Order of precedence:
/// 1. **User rules** ("always put X into Y") – explicit, highest priority.
/// 2. **Learned** from the user's own earlier corrections for the same payee.
/// 3. **Built-in keywords** for common German merchants and booking texts.
///
/// The result carries a confidence and the reason, so the UI can show *why* (and the user can
/// correct it, which feeds step 2).
public struct Categorizer: Sendable {
    public struct Rule: Hashable, Sendable, Codable {
        public enum Match: Hashable, Sendable, Codable {
            case payeeContains(String)
            case purposeContains(String)
            case iban(String)
        }
        public var match: Match
        public var categoryKey: String

        public init(match: Match, categoryKey: String) {
            self.match = match
            self.categoryKey = categoryKey
        }
    }

    public struct Suggestion: Hashable, Sendable {
        public enum Reason: Hashable, Sendable {
            case rule
            case learned(occurrences: Int)
            case keyword(String)
        }
        public let categoryKey: String
        public let confidence: Double
        public let reason: Reason
    }

    public var rules: [Rule]
    /// payeeKey → (categoryKey → count), built from categorised history.
    var learned: [String: [String: Int]] = [:]

    public init(rules: [Rule] = [], history: [InsightTransaction] = []) {
        self.rules = rules
        learn(from: history)
    }

    public mutating func learn(from history: [InsightTransaction]) {
        for transaction in history {
            guard let key = transaction.payeeKey, let category = transaction.categoryKey else { continue }
            learned[key, default: [:]][category, default: 0] += 1
        }
    }

    public func suggest(for transaction: InsightTransaction) -> Suggestion? {
        let payee = Normalization.text(transaction.counterparty)
        let purpose = Normalization.text(transaction.purpose)

        for rule in rules {
            switch rule.match {
            case let .payeeContains(text) where payee.contains(Normalization.text(text)):
                return Suggestion(categoryKey: rule.categoryKey, confidence: 1, reason: .rule)
            case let .purposeContains(text) where purpose.contains(Normalization.text(text)):
                return Suggestion(categoryKey: rule.categoryKey, confidence: 1, reason: .rule)
            case let .iban(iban) where transaction.counterpartyIBAN == iban.filter({ !$0.isWhitespace }).uppercased():
                return Suggestion(categoryKey: rule.categoryKey, confidence: 1, reason: .rule)
            default:
                continue
            }
        }

        if let key = transaction.payeeKey, let counts = learned[key], let best = counts.max(by: { $0.value < $1.value }) {
            let total = counts.values.reduce(0, +)
            let share = Double(best.value) / Double(total)
            if share >= 0.6 {
                return Suggestion(categoryKey: best.key, confidence: min(0.95, 0.6 + 0.1 * Double(best.value)) * share, reason: .learned(occurrences: best.value))
            }
        }

        let haystack = payee + " " + purpose
        for (keyword, category) in Self.keywords where Self.containsWord(haystack, keyword) {
            // Direction sanity check: income keywords only for incoming money and vice versa.
            let isIncomeCategory = Self.incomeCategories.contains(category)
            if isIncomeCategory != transaction.amount.isPositive, category != "transfer" { continue }
            return Suggestion(categoryKey: category, confidence: 0.7, reason: .keyword(keyword))
        }
        return nil
    }

    static func containsWord(_ text: String, _ keyword: String) -> Bool {
        guard let range = text.range(of: keyword) else { return false }
        let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
        let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
        let isBoundary: (Character?) -> Bool = { character in
            guard let character else { return true }
            return !(character.isLetter || character.isNumber)
        }
        return isBoundary(before) && isBoundary(after)
    }

    static let incomeCategories: Set<String> = ["salary", "otherIncome"]

    /// Folded (lower-case, no diacritics) keywords → category system key. Order matters: first match wins.
    static let keywords: [(String, String)] = [
        ("gehalt", "salary"), ("lohn", "salary"), ("bezuege", "salary"), ("bezuge", "salary"),
        ("rewe", "groceries"), ("edeka", "groceries"), ("aldi", "groceries"), ("lidl", "groceries"),
        ("kaufland", "groceries"), ("netto", "groceries"), ("penny", "groceries"), ("tegut", "groceries"),
        ("denns", "groceries"), ("alnatura", "groceries"), ("globus", "groceries"), ("bio company", "groceries"),
        ("netflix", "subscriptions"), ("spotify", "subscriptions"), ("disney plus", "subscriptions"),
        ("apple.com/bill", "subscriptions"), ("dazn", "subscriptions"), ("audible", "subscriptions"),
        ("telekom", "subscriptions"), ("vodafone", "subscriptions"), ("o2", "subscriptions"), ("1&1", "subscriptions"),
        ("fitness", "leisure"), ("mcfit", "leisure"), ("urban sports", "leisure"), ("kino", "leisure"),
        ("stadtwerke", "utilities"), ("vattenfall", "utilities"), ("e.on", "utilities"), ("eon", "utilities"),
        ("enbw", "utilities"), ("rwe", "utilities"), ("strom", "utilities"), ("gas", "utilities"),
        ("rundfunk", "utilities"), ("ard zdf", "utilities"),
        ("miete", "housing"), ("hausverwaltung", "housing"), ("wohnungsbau", "housing"), ("nebenkosten", "housing"),
        ("allianz", "insurance"), ("huk", "insurance"), ("ergo", "insurance"), ("axa", "insurance"),
        ("versicherung", "insurance"), ("debeka", "insurance"), ("techniker krankenkasse", "insurance"),
        ("deutsche bahn", "mobility"), ("db vertrieb", "mobility"), ("bvg", "mobility"), ("mvg", "mobility"),
        ("hvv", "mobility"), ("shell", "mobility"), ("aral", "mobility"), ("esso", "mobility"), ("jet", "mobility"),
        ("tankstelle", "mobility"), ("uber", "mobility"), ("flixbus", "mobility"), ("sixt", "mobility"),
        ("apotheke", "health"), ("arzt", "health"), ("zahnarzt", "health"), ("dm drogerie", "health"),
        ("rossmann", "health"),
        ("lieferando", "dining"), ("restaurant", "dining"), ("mcdonalds", "dining"), ("burger king", "dining"),
        ("starbucks", "dining"), ("cafe", "dining"), ("baeckerei", "dining"), ("backerei", "dining"),
        ("amazon", "shopping"), ("zalando", "shopping"), ("ikea", "shopping"), ("mediamarkt", "shopping"),
        ("saturn", "shopping"), ("otto", "shopping"), ("ebay", "shopping"),
        ("lufthansa", "travel"), ("ryanair", "travel"), ("eurowings", "travel"), ("booking.com", "travel"),
        ("airbnb", "travel"), ("hotel", "travel"),
        ("geldautomat", "cash"), ("bargeldauszahlung", "cash"), ("atm", "cash"), ("auszahlung", "cash"),
        ("umbuchung", "transfer"), ("uebertrag", "transfer"), ("ubertrag", "transfer"),
    ]
}
