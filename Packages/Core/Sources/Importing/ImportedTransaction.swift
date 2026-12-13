// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import Money

/// A calendar day without time zone, as banks report booking dates.
public struct BankDate: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        let calendar = Calendar(identifier: .gregorian)
        guard (1900...2200).contains(year), components.isValidDate(in: calendar) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    public static func < (lhs: BankDate, rhs: BankDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// ISO 8601 date, e.g. `2026-12-13`.
    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// One transaction read from a bank export, before it is matched to an account in the app.
public struct ImportedTransaction: Hashable, Sendable {
    public var bookingDate: BankDate
    public var valueDate: BankDate?
    /// Negative = money left the account.
    public var amount: Money
    public var counterpartyName: String?
    public var counterpartyIBAN: String?
    public var purpose: String?
    public var bookingText: String?
    /// Bank's own reference (e.g. CAMT `AcctSvcrRef`), if available.
    public var bankReference: String?
    /// `true` for pending ("vorgemerkt") entries that may still change.
    public var isPending: Bool
    /// Stable identity used to skip duplicates when the same export is imported twice.
    public var fingerprint: String

    public init(
        bookingDate: BankDate,
        valueDate: BankDate? = nil,
        amount: Money,
        counterpartyName: String? = nil,
        counterpartyIBAN: String? = nil,
        purpose: String? = nil,
        bookingText: String? = nil,
        bankReference: String? = nil,
        isPending: Bool = false,
        occurrence: Int = 0
    ) {
        self.bookingDate = bookingDate
        self.valueDate = valueDate
        self.amount = amount
        self.counterpartyName = counterpartyName.nonEmpty
        self.counterpartyIBAN = counterpartyIBAN.map(IBAN.normalize).nonEmpty
        self.purpose = purpose.nonEmpty
        self.bookingText = bookingText.nonEmpty
        self.bankReference = bankReference.nonEmpty
        self.isPending = isPending
        self.fingerprint = Self.makeFingerprint(
            bookingDate: bookingDate, amount: amount, counterpartyName: counterpartyName,
            purpose: purpose, bankReference: bankReference, occurrence: occurrence
        )
    }

    /// Hash over the fields that identify a booking. `occurrence` separates genuinely identical
    /// rows within one file (e.g. two coffees of the same price on the same day).
    static func makeFingerprint(bookingDate: BankDate, amount: Money, counterpartyName: String?, purpose: String?, bankReference: String?, occurrence: Int) -> String {
        let parts: [String]
        if let reference = bankReference?.trimmingCharacters(in: .whitespaces), !reference.isEmpty {
            parts = ["ref", reference, amount.currency.code, String(amount.minorUnits)]
        } else {
            parts = [
                "row", bookingDate.description, amount.currency.code, String(amount.minorUnits),
                normalizeForFingerprint(counterpartyName), normalizeForFingerprint(purpose), String(occurrence),
            ]
        }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizeForFingerprint(_ text: String?) -> String {
        (text ?? "")
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

public enum IBAN {
    /// Removes spaces and upper-cases, e.g. `de89 3704 0044` → `DE893704 0044`.
    public static func normalize(_ value: String) -> String {
        value.filter { !$0.isWhitespace }.uppercased()
    }

    /// Checks the ISO 13616 mod-97 checksum.
    public static func isValid(_ value: String) -> Bool {
        let iban = normalize(value)
        guard (15...34).contains(iban.count), iban.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        let rearranged = iban.dropFirst(4) + iban.prefix(4)
        var remainder = 0
        for character in rearranged {
            let digits: String
            if let digit = character.wholeNumberValue {
                digits = String(digit)
            } else if let ascii = character.asciiValue {
                digits = String(Int(ascii) - 55) // A = 10
            } else {
                return false
            }
            for digit in digits {
                remainder = (remainder * 10 + digit.wholeNumberValue!) % 97
            }
        }
        return remainder == 1
    }
}

extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let trimmed = self?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
