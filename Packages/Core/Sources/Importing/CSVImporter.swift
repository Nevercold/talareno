// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

public enum ImportError: Error, Equatable, Sendable {
    case fileTooLarge(limit: Int)
    case tooManyRows(limit: Int)
    case undecodableText
    case unterminatedQuote
    case noHeaderFound
    case invalidXML(String)
    case unsupportedDocument
}

public struct ImportOptions: Sendable {
    /// Used when the export has no currency column.
    public var defaultCurrency: Currency
    public var maxBytes: Int
    public var maxRows: Int

    public init(defaultCurrency: Currency = .eur, maxBytes: Int = 20 * 1024 * 1024, maxRows: Int = 200_000) {
        self.defaultCurrency = defaultCurrency
        self.maxBytes = maxBytes
        self.maxRows = maxRows
    }
}

public struct ImportResult: Sendable {
    public var transactions: [ImportedTransaction]
    /// Rows that could not be read, with 1-based line number in the data section and reason.
    public var skipped: [SkippedRow]
    /// Account IBAN found in the file (CAMT statement or CSV account column), if any.
    public var accountIBAN: String?

    public struct SkippedRow: Hashable, Sendable {
        public let row: Int
        public let reason: String
    }
}

/// Reads CSV exports of (mainly German) banks without per-bank presets: the header row is
/// located automatically and columns are recognised by their names (Buchungstag, Betrag,
/// Verwendungszweck, …). Works for Sparkasse (CSV-CAMT), ING, DKB, comdirect, N26 and similar
/// layouts; unknown layouts fail with `noHeaderFound` instead of guessing.
public enum CSVImporter {
    public static func read(_ data: Data, options: ImportOptions = ImportOptions()) throws -> ImportResult {
        guard data.count <= options.maxBytes else { throw ImportError.fileTooLarge(limit: options.maxBytes) }
        guard let text = TextDecoding.decode(data) else { throw ImportError.undecodableText }
        let delimiter = CSVParser.detectDelimiter(text)
        let rows = try CSVParser.parse(text, delimiter: delimiter, maxRows: options.maxRows)

        guard let (headerIndex, mapping) = findHeader(in: rows) else { throw ImportError.noHeaderFound }

        var result = ImportResult(transactions: [], skipped: [], accountIBAN: nil)
        var occurrences: [String: Int] = [:]

        for (offset, row) in rows.dropFirst(headerIndex + 1).enumerated() {
            let rowNumber = offset + 1
            guard row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { continue }
            do {
                var transaction = try makeTransaction(row, mapping: mapping, options: options)
                // Disambiguate identical rows inside one file.
                let key = transaction.fingerprint
                let occurrence = occurrences[key, default: 0]
                occurrences[key] = occurrence + 1
                if occurrence > 0 {
                    transaction = ImportedTransaction(
                        bookingDate: transaction.bookingDate, valueDate: transaction.valueDate, amount: transaction.amount,
                        counterpartyName: transaction.counterpartyName, counterpartyIBAN: transaction.counterpartyIBAN,
                        purpose: transaction.purpose, bookingText: transaction.bookingText,
                        bankReference: transaction.bankReference, isPending: transaction.isPending, occurrence: occurrence
                    )
                }
                result.transactions.append(transaction)
                if result.accountIBAN == nil, let column = mapping[.accountIBAN], let value = row[safe: column], IBAN.isValid(value) {
                    result.accountIBAN = IBAN.normalize(value)
                }
            } catch let error as RowError {
                result.skipped.append(.init(row: rowNumber, reason: error.description))
            }
        }
        return result
    }

    // MARK: Column roles

    enum Role: CaseIterable {
        case bookingDate, valueDate, amount, debit, credit, currency
        case counterparty, payer, payee, counterpartyIBAN, purpose, bookingText, status, accountIBAN, reference
    }

    /// Normalised header names per role (lower-case, umlauts folded, only letters and digits).
    static let synonyms: [Role: Set<String>] = [
        .bookingDate: ["buchungstag", "buchungsdatum", "buchung", "datum", "bookingdate", "date", "transactiondate", "buchungstagdatum"],
        .valueDate: ["valutadatum", "valuta", "wertstellung", "wertstellungsdatum", "valuedate"],
        .amount: ["betrag", "betrageur", "amount", "amounteur", "umsatz", "umsatzineur", "betraginEUR".lowercased()],
        .debit: ["soll", "belastung", "debit", "ausgang", "sollbetrag"],
        .credit: ["haben", "gutschrift", "credit", "eingang", "habenbetrag"],
        .currency: ["waehrung", "currency", "whrg", "wahrung"],
        .counterparty: ["beguenstigterzahlungspflichtiger", "auftraggeberempfaenger", "auftraggeberbeguenstigter", "name", "payee", "partnername", "empfaenger", "zahlungsbeteiligter", "namezahlungsbeteiligter", "counterparty"],
        .payer: ["zahlungspflichtiger", "zahlungspflichtiger"],
        .payee: ["zahlungsempfaengerin", "zahlungsempfaenger"],
        .counterpartyIBAN: ["kontonummeriban", "iban", "partneriban", "ibanzahlungsbeteiligter", "gegenkontoiban", "kontonummer"],
        .purpose: ["verwendungszweck", "paymentreference", "reference", "purpose", "buchungsdetails", "beschreibung", "description", "vorgang"],
        .bookingText: ["buchungstext", "umsatztyp", "type", "transactiontype", "umsatzart", "buchungsart"],
        .status: ["status"],
        .accountIBAN: ["auftragskonto", "kontoiban", "ibanauftragskonto"],
        .reference: ["kundenreferenzendtoend", "endtoendreferenz", "referenz"],
    ]

    static func normalizeHeader(_ header: String) -> String {
        header.lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The first row within the first 40 that maps at least a booking date and an amount.
    static func findHeader(in rows: [[String]]) -> (Int, [Role: Int])? {
        for (index, row) in rows.prefix(40).enumerated() {
            let mapping = mapColumns(row)
            let hasAmount = mapping[.amount] != nil || (mapping[.debit] != nil && mapping[.credit] != nil)
            if mapping[.bookingDate] != nil, hasAmount { return (index, mapping) }
        }
        return nil
    }

    static func mapColumns(_ header: [String]) -> [Role: Int] {
        var mapping: [Role: Int] = [:]
        let normalized = header.map(normalizeHeader)
        for role in Role.allCases {
            guard let names = synonyms[role] else { continue }
            if let index = normalized.firstIndex(where: { names.contains($0) }) {
                mapping[role] = index
            }
        }
        // Several banks (ING) have two currency columns: prefer the one right after the amount.
        if let amount = mapping[.amount], normalized.indices.contains(amount + 1),
           synonyms[.currency]!.contains(normalized[amount + 1]) {
            mapping[.currency] = amount + 1
        }
        // "Buchung" can be both date (ING) and something else; never map the same column twice.
        if mapping[.valueDate] == mapping[.bookingDate] { mapping[.valueDate] = nil }
        return mapping
    }

    // MARK: Rows

    struct RowError: Error, CustomStringConvertible {
        let description: String
    }

    static func makeTransaction(_ row: [String], mapping: [Role: Int], options: ImportOptions) throws -> ImportedTransaction {
        func value(_ role: Role) -> String? {
            guard let column = mapping[role] else { return nil }
            return row[safe: column]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let dateText = value(.bookingDate), let bookingDate = DateParser.parse(dateText) else {
            throw RowError(description: "Buchungsdatum fehlt oder ist ungültig")
        }

        let amountValue: Decimal
        if let text = value(.amount), let parsed = AmountParser.parse(text) {
            amountValue = parsed
        } else if mapping[.debit] != nil || mapping[.credit] != nil {
            let debit = value(.debit).flatMap(AmountParser.parse) ?? 0
            let credit = value(.credit).flatMap(AmountParser.parse) ?? 0
            guard debit != 0 || credit != 0 else { throw RowError(description: "Betrag fehlt") }
            amountValue = credit.magnitude - debit.magnitude
        } else {
            throw RowError(description: "Betrag fehlt oder ist ungültig")
        }

        let currency = value(.currency).flatMap { Currency(code: $0) } ?? options.defaultCurrency
        let amount: Money
        do {
            amount = try Money(amountValue, currency: currency)
        } catch {
            throw RowError(description: "Betrag ist zu groß")
        }

        let counterparty: String? = {
            if let generic = value(.counterparty).nonEmpty { return generic }
            // DKB: separate payer and payee columns – pick the other side of the booking.
            return amount.isNegative ? value(.payee).nonEmpty ?? value(.payer).nonEmpty : value(.payer).nonEmpty ?? value(.payee).nonEmpty
        }()

        let status = value(.status)?.lowercased() ?? ""
        let pending = status.contains("vorgemerkt") || status.contains("pending") || status.contains("umsatz vorgemerkt")

        return ImportedTransaction(
            bookingDate: bookingDate,
            valueDate: value(.valueDate).flatMap(DateParser.parse),
            amount: amount,
            counterpartyName: counterparty,
            counterpartyIBAN: value(.counterpartyIBAN),
            purpose: value(.purpose),
            bookingText: value(.bookingText),
            bankReference: nil, // CSV references (e.g. "NOTPROVIDED") are not reliable enough for identity.
            isPending: pending
        )
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
