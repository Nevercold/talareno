// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money

extension Balance {
    /// The bank's booked balance as `Money` (sign kept as sent, e.g. "-12.50").
    public var money: Money? {
        guard let currency = Currency(code: balanceAmount.currency),
              let value = Decimal(string: balanceAmount.amount, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        return try? Money(value, currency: currency)
    }

    /// The balance that matches the sum of booked transactions: closing/interim booked first,
    /// available balances only as a fallback (they may include credit lines).
    public static func booked(in balances: [Balance]) -> Balance? {
        for type in ["CLBD", "ITBD", "XPCD", "OPBD", "CLAV", "ITAV", "OTHR"] {
            if let match = balances.first(where: { $0.balanceType?.uppercased() == type }) { return match }
        }
        return balances.first
    }
}

extension BankTransaction {
    /// Converts an Enable Banking transaction into the common import model, so API data goes
    /// through the same pipeline (categorisation, contract detection, dedup) as CSV/CAMT files.
    public func importedTransaction() throws -> ImportedTransaction {
        guard let currency = Currency(code: transactionAmount.currency),
              let magnitude = Decimal(string: transactionAmount.amount, locale: Locale(identifier: "en_US_POSIX"))
        else { throw BankingError.invalidResponse }

        let isDebit = creditDebitIndicator == "DBIT"
        let amount = try Money(isDebit ? -magnitude.magnitude : magnitude.magnitude, currency: currency)

        guard let dateText = bookingDate ?? valueDate ?? transactionDate,
              let date = Self.parseDay(dateText)
        else { throw BankingError.invalidResponse }

        let purpose = remittanceInformation?.filter { !$0.isEmpty }.joined(separator: " ")
        let counterparty = isDebit ? creditor?.name : debtor?.name
        let counterpartyAccount = isDebit ? creditorAccount?.iban : debtorAccount?.iban

        return ImportedTransaction(
            bookingDate: date,
            valueDate: valueDate.flatMap(Self.parseDay),
            amount: amount,
            counterpartyName: counterparty,
            counterpartyIBAN: counterpartyAccount,
            purpose: purpose,
            bookingText: note,
            bankReference: entryReference ?? transactionID,
            isPending: status == "PDNG"
        )
    }

    static func parseDay(_ text: String) -> BankDate? {
        let fields = text.prefix(10).split(separator: "-")
        guard fields.count == 3, let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]) else { return nil }
        return BankDate(year: year, month: month, day: day)
    }
}
