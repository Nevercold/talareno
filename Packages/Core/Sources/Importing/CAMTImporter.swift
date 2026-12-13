// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money

/// Reads ISO 20022 cash-management XML (camt.052 intraday report, camt.053 statement,
/// camt.054 notification) – the format German banks offer as "CAMT" download.
///
/// Security: external entities and DTDs are not resolved (no XXE); size is limited by `ImportOptions`.
public enum CAMTImporter {
    public static func read(_ data: Data, options: ImportOptions = ImportOptions()) throws -> ImportResult {
        guard data.count <= options.maxBytes else { throw ImportError.fileTooLarge(limit: options.maxBytes) }

        let delegate = Delegate(options: options)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse() else {
            if let error = delegate.abortError { throw error }
            throw ImportError.invalidXML(parser.parserError?.localizedDescription ?? "unknown")
        }
        if let error = delegate.abortError { throw error }
        guard delegate.sawDocument else { throw ImportError.unsupportedDocument }

        return ImportResult(transactions: delegate.transactions, skipped: delegate.skipped, accountIBAN: delegate.accountIBAN)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let options: ImportOptions
        var transactions: [ImportedTransaction] = []
        var skipped: [ImportResult.SkippedRow] = []
        var accountIBAN: String?
        var sawDocument = false
        var abortError: ImportError?

        private var path: [String] = []
        private var text = ""
        private var entry: Entry?
        private var entryCount = 0
        private var occurrences: [String: Int] = [:]

        struct Entry {
            var amount: String?
            var currency: String?
            var creditDebit: String?
            var status: String?
            var bookingDate: String?
            var valueDate: String?
            var reference: String?
            var debtorName: String?
            var creditorName: String?
            var debtorIBAN: String?
            var creditorIBAN: String?
            var unstructured: [String] = []
            var additionalInfo: String?
            var bankTransactionCode: String?
        }

        init(options: ImportOptions) {
            self.options = options
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(elementName)
            text = ""
            if elementName == "Document", namespaceURI?.contains("camt.05") == true { sawDocument = true }
            if elementName == "Ntry" {
                entry = Entry()
                entryCount += 1
                if entryCount > options.maxRows {
                    abortError = .tooManyRows(limit: options.maxRows)
                    parser.abortParsing()
                }
            }
            if elementName == "Amt", path.count >= 2, path[path.count - 2] == "Ntry", var current = entry {
                current.currency = attributes["Ccy"]
                entry = current
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer {
                path.removeLast()
                text = ""
            }

            if entry == nil {
                // Statement account: Stmt|Rpt|Ntfctn > Acct > Id > IBAN
                if elementName == "IBAN", path.suffix(3) == ["Acct", "Id", "IBAN"], accountIBAN == nil {
                    accountIBAN = IBAN.normalize(value)
                }
                return
            }

            if elementName == "Ntry" {
                finishEntry()
                entry = nil
                return
            }

            guard var current = entry, !value.isEmpty else { return }
            let parent = path.count >= 2 ? path[path.count - 2] : ""

            switch elementName {
            case "Amt" where parent == "Ntry":
                current.amount = value
            case "CdtDbtInd" where parent == "Ntry":
                current.creditDebit = value
            case "Sts" where parent == "Ntry":
                current.status = value // camt v2–v7: <Sts>BOOK</Sts>
            case "Cd" where parent == "Sts":
                current.status = value // camt v8+: <Sts><Cd>BOOK</Cd></Sts>
            case "Dt" where parent == "BookgDt", "DtTm" where parent == "BookgDt":
                current.bookingDate = current.bookingDate ?? value
            case "Dt" where parent == "ValDt", "DtTm" where parent == "ValDt":
                current.valueDate = current.valueDate ?? value
            case "AcctSvcrRef" where parent == "Ntry":
                current.reference = value
            case "Nm" where path.contains("RltdPties") && path.contains("Dbtr"):
                current.debtorName = current.debtorName ?? value
            case "Nm" where path.contains("RltdPties") && path.contains("Cdtr"):
                current.creditorName = current.creditorName ?? value
            case "IBAN" where path.contains("DbtrAcct"):
                current.debtorIBAN = current.debtorIBAN ?? value
            case "IBAN" where path.contains("CdtrAcct"):
                current.creditorIBAN = current.creditorIBAN ?? value
            case "Ustrd":
                current.unstructured.append(value)
            case "AddtlNtryInf":
                current.additionalInfo = value
            case "Cd" where parent == "Prtry" && path.contains("BkTxCd"):
                current.bankTransactionCode = current.bankTransactionCode ?? value
            default:
                return
            }
            entry = current
        }

        private func finishEntry() {
            guard let entry else { return }
            let row = transactions.count + skipped.count + 1

            guard let amountText = entry.amount, let magnitude = Decimal(string: amountText, locale: Locale(identifier: "en_US_POSIX")) else {
                skipped.append(.init(row: row, reason: "Betrag fehlt"))
                return
            }
            guard let dateText = entry.bookingDate ?? entry.valueDate, let bookingDate = DateParser.parse(dateText) else {
                skipped.append(.init(row: row, reason: "Buchungsdatum fehlt"))
                return
            }
            let currency = entry.currency.flatMap { Currency(code: $0) } ?? options.defaultCurrency
            let isDebit = entry.creditDebit == "DBIT"
            guard let amount = try? Money(isDebit ? -magnitude.magnitude : magnitude.magnitude, currency: currency) else {
                skipped.append(.init(row: row, reason: "Betrag ist zu groß"))
                return
            }

            let purpose = entry.unstructured.isEmpty ? nil : entry.unstructured.joined(separator: " ")
            let counterpartyName = isDebit ? entry.creditorName : entry.debtorName
            var transaction = ImportedTransaction(
                bookingDate: bookingDate,
                valueDate: entry.valueDate.flatMap(DateParser.parse),
                amount: amount,
                counterpartyName: counterpartyName,
                counterpartyIBAN: isDebit ? entry.creditorIBAN : entry.debtorIBAN,
                purpose: purpose,
                bookingText: entry.additionalInfo ?? entry.bankTransactionCode,
                bankReference: entry.reference,
                isPending: entry.status == "PDNG"
            )
            let occurrence = occurrences[transaction.fingerprint, default: 0]
            occurrences[transaction.fingerprint] = occurrence + 1
            if occurrence > 0, entry.reference == nil {
                transaction = ImportedTransaction(
                    bookingDate: bookingDate, valueDate: transaction.valueDate, amount: amount,
                    counterpartyName: counterpartyName, counterpartyIBAN: transaction.counterpartyIBAN,
                    purpose: purpose, bookingText: transaction.bookingText, bankReference: nil,
                    isPending: transaction.isPending, occurrence: occurrence
                )
            }
            transactions.append(transaction)
        }
    }
}
