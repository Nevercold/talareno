// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money

/// Suggests amount, date and merchant from the recognised text of a receipt.
///
/// Heuristics for German receipts (the Foundation Models path in the app can improve on this
/// when Apple Intelligence is available). The app only *suggests*; people confirm (docs/architecture.md).
public enum ReceiptParser {
    public struct Suggestion: Hashable, Sendable {
        public var total: Money?
        public var date: BankDate?
        public var merchant: String?
        /// Which line the total came from – shown to the user as reason.
        public var totalLine: String?

        public init(total: Money? = nil, date: BankDate? = nil, merchant: String? = nil, totalLine: String? = nil) {
            self.total = total
            self.date = date
            self.merchant = merchant
            self.totalLine = totalLine
        }
    }

    /// Checked in order: a line with a stronger keyword wins over payment-method lines
    /// ("Geg. BAR 10,00" is the cash handed over, not the total).
    static let totalKeywordTiers: [[String]] = [
        ["zu zahlen", "gesamtbetrag", "endbetrag", "zahlbetrag", "summe", "gesamt", "total", "betrag eur"],
        ["ec-karte", "girocard", "kartenzahlung", "visa", "mastercard", "bar"],
    ]
    static let excludedKeywords = ["mwst", "ust", "netto", "steuer", "rückgeld", "ruckgeld", "gegeben", "geg.", "tip", "trinkgeld", "zwischensumme"]

    public static func parse(_ text: String, currency: Currency = .eur) -> Suggestion {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var suggestion = Suggestion()
        suggestion.merchant = lines.first { line in
            line.count >= 3 && line.contains(where: \.isLetter) && amounts(in: line).isEmpty && DateParserBridge.date(in: line) == nil
        }

        // Total: the largest amount on a line with a total keyword; else the largest amount overall.
        var best: (value: Decimal, line: String)?
        for tier in totalKeywordTiers where best == nil {
            for line in lines {
                let folded = line.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
                guard tier.contains(where: { folded.contains($0) }),
                      !excludedKeywords.contains(where: { folded.contains($0) })
                else { continue }
                for value in amounts(in: line) where value > (best?.value ?? 0) {
                    best = (value, line)
                }
            }
        }
        if best == nil {
            for line in lines {
                let folded = line.lowercased()
                guard !excludedKeywords.contains(where: { folded.contains($0) }) else { continue }
                for value in amounts(in: line) where value > (best?.value ?? 0) {
                    best = (value, line)
                }
            }
        }
        if let best {
            suggestion.total = try? Money(best.value, currency: currency)
            suggestion.totalLine = best.line
        }

        suggestion.date = lines.lazy.compactMap(DateParserBridge.date(in:)).first
        return suggestion
    }

    /// Amounts with exactly two decimals (`12,99`, `1.234,50`, `12.99`) – avoids article numbers and quantities.
    static func amounts(in line: String) -> [Decimal] {
        var results: [Decimal] = []
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            guard characters[index].isNumber else { index += 1; continue }
            var end = index
            while end < characters.count, characters[end].isNumber || characters[end] == "." || characters[end] == "," { end += 1 }
            let token = String(characters[index..<end])
            if token.count >= 4,
               let separator = token.dropLast(2).last, separator == "," || separator == ".",
               token.suffix(2).allSatisfy(\.isNumber) {
                let integerPart = token.dropLast(3).filter(\.isNumber)
                if let value = Decimal(string: "\(integerPart.isEmpty ? "0" : String(integerPart)).\(token.suffix(2))", locale: Locale(identifier: "en_US_POSIX")) {
                    results.append(value)
                }
            }
            index = end
        }
        return results
    }
}

/// Finds a date like `13.12.2026`, `13.12.26` or `2026-12-13` anywhere in a line.
enum DateParserBridge {
    static func date(in line: String) -> BankDate? {
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        for token in tokens {
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: ",;:()"))
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 3, let day = Int(parts[0]), let month = Int(parts[1]), var year = Int(parts[2]) {
                if parts[2].count == 2 { year += 2000 }
                if let date = BankDate(year: year, month: month, day: day) { return date }
            }
            let iso = trimmed.prefix(10).split(separator: "-")
            if iso.count == 3, iso[0].count == 4, let year = Int(iso[0]), let month = Int(iso[1]), let day = Int(iso[2]),
               let date = BankDate(year: year, month: month, day: day) {
                return date
            }
        }
        return nil
    }
}

/// Suggests which transaction a receipt belongs to: same absolute amount, date within ±3 days.
public enum ReceiptMatcher {
    public struct Candidate: Sendable {
        public let id: UUID
        public let date: BankDate
        public let amount: Money
        public init(id: UUID, date: BankDate, amount: Money) {
            self.id = id
            self.date = date
            self.amount = amount
        }
    }

    public static func bestMatch(total: Money, date: BankDate?, candidates: [Candidate], toleranceDays: Int = 3) -> UUID? {
        let calendar = Calendar(identifier: .gregorian)
        func day(_ value: BankDate) -> Date { calendar.date(from: DateComponents(year: value.year, month: value.month, day: value.day))! }
        let matching = candidates.filter { $0.amount.currency == total.currency && $0.amount.minorUnits.magnitude == total.minorUnits.magnitude }
        guard let date else { return matching.count == 1 ? matching.first?.id : nil }
        return matching
            .map { ($0.id, abs(calendar.dateComponents([.day], from: day(date), to: day($0.date)).day ?? .max)) }
            .filter { $0.1 <= toleranceDays }
            .min { $0.1 < $1.1 }?.0
    }
}

extension ReceiptParser {
    public struct Item: Hashable, Sendable {
        public var name: String
        public var amount: Money
        public init(name: String, amount: Money) {
            self.name = name
            self.amount = amount
        }
    }

    /// Lines that are not positions: totals, tax, payment and change.
    static let nonItemWords = [
        "summe", "total", "gesamt", "zwischensumme", "mwst", "ust", "steuer", "netto", "brutto", "bar", "geg.", "gegeben",
        "rückgeld", "rueckgeld", "wechselgeld", "ec", "karte", "girocard", "visa", "mastercard", "zahlung", "trinkgeld",
        "datum", "uhrzeit", "beleg", "kasse", "tse", "pfand zurück",
    ]

    /// Positions of a receipt: lines with a name and exactly one trailing amount ("Pizza Margherita
    /// 9,50 A", "2 x Bier 7,00"). Totals, tax and payment lines are skipped.
    public static func items(_ text: String, currency: Currency = .eur) -> [Item] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            let words = lower.split(whereSeparator: { !$0.isLetter && $0 != "." })
            guard !words.contains(where: { nonItemWords.contains(String($0)) }) else { return nil }
            let values = amounts(in: line)
            guard values.count == 1, let value = values.first, value > 0,
                  let money = try? Money(value, currency: currency)
            else { return nil }
            // Name: everything before the amount, without quantity prefixes and tax letters.
            guard let range = line.range(of: #"-?\d{1,6}[.,]\d{2}"#, options: [.regularExpression, .backwards]) else { return nil }
            var name = String(line[..<range.lowerBound])
            name = name.replacingOccurrences(of: #"^\s*\d+\s*[xX×*]\s*"#, with: "", options: .regularExpression)
            name = name.replacingOccurrences(of: #"\s*(€|EUR)\s*$"#, with: "", options: .regularExpression)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard name.count >= 2, name.contains(where: \.isLetter) else { return nil }
            return Item(name: name, amount: money)
        }
    }
}
