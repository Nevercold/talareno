// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

/// EPC QR code ("GiroCode", EPC069-12 version 002) for a SEPA credit transfer. Banking apps scan it
/// and prefill the transfer – no payment provider or licence involved.
public enum GiroCode {
    public enum Error: Swift.Error, Equatable {
        case notEuro
        case invalidIBAN
        case invalidAmount
        case nameMissing
    }

    /// The text to encode in the QR code (UTF-8, error correction level M).
    public static func payload(name: String, iban: String, amount: Money, reference: String) throws -> String {
        guard amount.currency.code == "EUR" else { throw Error.notEuro }
        let normalizedIBAN = iban.filter { !$0.isWhitespace }.uppercased()
        guard (15...34).contains(normalizedIBAN.count), normalizedIBAN.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw Error.invalidIBAN
        }
        // EPC: 0.01 … 999 999 999.99 EUR
        guard amount.minorUnits >= 1, amount.minorUnits <= 99_999_999_999 else { throw Error.invalidAmount }
        let cleanName = clean(name, limit: 70)
        guard !cleanName.isEmpty else { throw Error.nameMissing }

        let euros = amount.minorUnits / 100
        let cents = amount.minorUnits % 100
        let lines = [
            "BCD",              // service tag
            "002",              // version
            "1",                // UTF-8
            "SCT",              // SEPA credit transfer
            "",                 // BIC (optional in version 002)
            cleanName,
            normalizedIBAN,
            "EUR\(euros).\(String(format: "%02lld", cents))",
            "",                 // purpose code
            "",                 // structured reference
            clean(reference, limit: 140),
        ]
        return lines.joined(separator: "\n")
    }

    static func clean(_ text: String, limit: Int) -> String {
        String(text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}
