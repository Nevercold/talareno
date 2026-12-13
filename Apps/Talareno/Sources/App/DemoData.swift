// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Storage

/// Sample data: lets people (and App Review, Guideline 2.1) try every feature without a bank
/// connection or CSV file. Clearly marked as demo in account names.
enum DemoData {
    /// Demo accounts are recognised by this suffix, so removing them never touches real data.
    static let nameSuffix = " (Demo)"

    static func isDemo(_ account: Account) -> Bool {
        account.name.hasSuffix(nameSuffix)
    }

    static func load(into database: AppDatabase, categories: [TransactionCategory]) throws {
        let giro = Account(name: "Girokonto (Demo)", kind: .checking, iban: "DE89 3704 0044 0532 0130 00", bankName: "Beispielbank", openingBalance: 120_000)
        let savings = Account(name: "Tagesgeld (Demo)", kind: .savings, openingBalance: 850_000)
        try database.save(giro)
        try database.save(savings)

        let today = BankDate.today
        var entries: [ImportedTransaction] = []
        func add(_ monthOffset: Int, _ day: Int, _ cents: Int64, _ payee: String, _ purpose: String, iban: String? = nil) {
            let base = Calendar.current.date(byAdding: .month, value: monthOffset, to: today.startOfMonth.date)!
            let parts = Calendar.current.dateComponents([.year, .month], from: base)
            guard let date = BankDate(year: parts.year!, month: parts.month!, day: day), date <= today else { return }
            entries.append(ImportedTransaction(bookingDate: date, amount: Money(minorUnits: cents, currency: .eur), counterpartyName: payee, counterpartyIBAN: iban, purpose: purpose))
        }

        for month in -4...0 {
            add(month, 1, 325_000, "Beispiel GmbH", "Gehalt")
            add(month, 2, -85_000, "Hausverwaltung Sonnenhof", "Miete", iban: "DE02120300000000202051")
            add(month, 5, -8_400, "Stadtwerke Beispielstadt", "Strom Abschlag")
            add(month, 12, month < -1 ? -1_299 : -1_399, "Netflix", "Abo")
            add(month, 15, -999, "Spotify", "Premium")
            add(month, 20, -4_590, "Fitnessstudio Aktiv", "Mitgliedsbeitrag")
            add(month, 3, -6_312, "REWE Markt", "Einkauf")
            add(month, 9, -4_187, "EDEKA", "Einkauf")
            add(month, 17, -5_530, "Lidl", "Einkauf")
            add(month, 23, -2_890, "Restaurant Da Mario", "Abendessen")
            add(month, 26, -6_400, "Aral Tankstelle", "Tanken")
        }
        add(-2, 8, -12_999, "Online Shop", "Bestellung 4711")
        add(-2, 9, -12_999, "Online Shop", "Bestellung 4711") // looks like a double charge

        _ = try database.importTransactions(entries, into: giro.id, source: .manual)
    }
}
