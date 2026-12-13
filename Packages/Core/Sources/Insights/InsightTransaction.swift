// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money

/// The minimal view of a transaction the analysis functions need – independent of storage.
public struct InsightTransaction: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: BankDate
    public var amount: Money
    public var counterparty: String?
    public var counterpartyIBAN: String?
    public var purpose: String?
    public var categoryKey: String?

    public init(id: UUID = UUID(), date: BankDate, amount: Money, counterparty: String? = nil, counterpartyIBAN: String? = nil, purpose: String? = nil, categoryKey: String? = nil) {
        self.id = id
        self.date = date
        self.amount = amount
        self.counterparty = counterparty
        self.counterpartyIBAN = counterpartyIBAN
        self.purpose = purpose
        self.categoryKey = categoryKey
    }

    /// Grouping key for "the same payee": IBAN if present, else the normalised name.
    var payeeKey: String? {
        if let iban = counterpartyIBAN, !iban.isEmpty { return "iban:" + iban }
        guard let name = Normalization.payee(counterparty), !name.isEmpty else { return nil }
        return "name:" + name
    }
}

enum Normalization {
    /// Lower-case, folded diacritics, without legal suffixes, numbers and punctuation – so that
    /// "REWE Markt GmbH 1234" and "Rewe Markt" end up identical.
    static func payee(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "de_DE"))
        let words = folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
            .filter { !legalSuffixes.contains($0) }
        let result = words.joined(separator: " ")
        return result.isEmpty ? nil : result
    }

    static func text(_ raw: String?) -> String {
        (raw ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
    }

    static let legalSuffixes: Set<String> = ["gmbh", "ag", "kg", "se", "ug", "ohg", "ev", "co", "mbh", "inc", "ltd", "llc", "sa", "sarl", "bv", "nv", "haftungsbeschrankt"]
}

extension BankDate {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    var date: Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    init(_ date: Date) {
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: date)
        self = BankDate(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    func adding(days: Int) -> BankDate {
        BankDate(Self.calendar.date(byAdding: .day, value: days, to: date)!)
    }

    func adding(months: Int) -> BankDate {
        BankDate(Self.calendar.date(byAdding: .month, value: months, to: date)!)
    }

    func days(until other: BankDate) -> Int {
        Self.calendar.dateComponents([.day], from: date, to: other.date).day!
    }

    var endOfMonth: BankDate {
        let start = BankDate(year: year, month: month, day: 1)!
        return start.adding(months: 1).adding(days: -1)
    }
}
