// SPDX-License-Identifier: MPL-2.0

import Foundation

enum AmountParser {
    /// Parses amounts as banks write them: `-1.234,56`, `1,234.56`, `12,50-`, `+3,00 €`, `(12.00)`.
    /// The decimal separator is the last `,` or `.` if it is followed by 1–3 digits only and the
    /// other separator does not appear after it.
    static func parse(_ raw: String) -> Decimal? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var negative = false
        if text.hasPrefix("("), text.hasSuffix(")") {
            negative = true
            text = String(text.dropFirst().dropLast())
        }
        // Keep digits, separators and signs only (drops currency symbols, NBSP, apostrophes).
        text = text.filter { $0.isNumber || $0 == "," || $0 == "." || $0 == "-" || $0 == "+" || $0 == "−" }
        text = text.replacingOccurrences(of: "−", with: "-")
        if text.hasSuffix("-") {
            negative.toggle()
            text.removeLast()
        } else if text.hasPrefix("-") {
            negative.toggle()
            text.removeFirst()
        } else if text.hasPrefix("+") || text.hasSuffix("+") {
            text = text.replacingOccurrences(of: "+", with: "")
        }
        guard !text.isEmpty, !text.contains("-"), !text.contains("+") else { return nil }

        let lastComma = text.lastIndex(of: ",")
        let lastDot = text.lastIndex(of: ".")
        let decimalSeparator: Character?
        switch (lastComma, lastDot) {
        case (nil, nil):
            decimalSeparator = nil
        case let (comma?, nil):
            decimalSeparator = isDecimalTail(text, after: comma) && text.filter({ $0 == "," }).count == 1 ? "," : nil
        case let (nil, dot?):
            decimalSeparator = isDecimalTail(text, after: dot) && text.filter({ $0 == "." }).count == 1 ? "." : nil
        case let (comma?, dot?):
            decimalSeparator = comma > dot ? "," : "."
        }

        var normalized = ""
        for character in text {
            if character.isNumber {
                normalized.append(character)
            } else if character == decimalSeparator {
                normalized.append(".")
            }
        }
        guard !normalized.isEmpty, normalized != ".", let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return negative ? -value : value
    }

    private static func isDecimalTail(_ text: String, after index: String.Index) -> Bool {
        let tail = text[text.index(after: index)...]
        return (1...2).contains(tail.count) && tail.allSatisfy(\.isNumber)
    }
}

enum DateParser {
    /// Accepts `2026-12-13` (optionally followed by a time), `13.12.2026`, `13.12.26` and
    /// `13/12/2026` (European day-first order).
    static func parse(_ raw: String) -> BankDate? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // ISO 8601: take the date part before a time component.
        let isoPart = text.split(whereSeparator: { $0 == "T" || $0 == " " }).first.map(String.init) ?? ""
        let isoFields = isoPart.split(separator: "-", omittingEmptySubsequences: false)
        if isoFields.count == 3, isoFields[0].count == 4 {
            return make(year: isoFields[0], month: isoFields[1], day: isoFields[2], allowTwoDigitYear: false)
        }

        for separator: Character in [".", "/"] {
            let fields = text.split(separator: separator, omittingEmptySubsequences: false)
            if fields.count == 3 {
                return make(year: fields[2], month: fields[1], day: fields[0], allowTwoDigitYear: separator == ".")
            }
        }
        return nil
    }

    private static func make(year: Substring, month: Substring, day: Substring, allowTwoDigitYear: Bool) -> BankDate? {
        func number(_ field: Substring, digits: ClosedRange<Int>) -> Int? {
            guard digits.contains(field.count), field.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(field)
        }
        guard var yearValue = number(year, digits: allowTwoDigitYear ? 2...4 : 4...4),
              let monthValue = number(month, digits: 1...2),
              let dayValue = number(day, digits: 1...2)
        else { return nil }
        if year.count == 2 { yearValue += 2000 }
        guard year.count != 3 else { return nil }
        return BankDate(year: yearValue, month: monthValue, day: dayValue)
    }
}
