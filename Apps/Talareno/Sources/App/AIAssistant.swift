// SPDX-License-Identifier: MPL-2.0

import Foundation
import FoundationModels
import Importing
import Money

/// On-device AI (Apple Intelligence, `SystemLanguageModel`) – never a cloud model (docs/architecture.md).
///
/// Numbers are never produced by the model: tools compute them from the user's data, the model
/// only chooses the tool arguments and phrases the answer (HIG generative-ai.md: minimise
/// hallucinations). Data passed to the tools is an in-memory snapshot; nothing leaves the device.
enum AIAssistant {
    static var availability: SystemLanguageModel.Availability { SystemLanguageModel.default.availability }

    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    /// Text explaining why the features are not available, or `nil` if they are.
    static var unavailableReason: String? {
        switch availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "Dieses Gerät unterstützt Apple Intelligence nicht."
        case .unavailable(.appleIntelligenceNotEnabled): "Aktiviere Apple Intelligence in den Systemeinstellungen, um diese Funktion zu nutzen."
        case .unavailable(.modelNotReady): "Das Sprachmodell wird noch geladen. Versuche es später erneut."
        case .unavailable: "Apple Intelligence ist gerade nicht verfügbar."
        }
    }

    // MARK: Questions about your finances

    /// Plain, Sendable copy of the data the tools may read.
    struct Row: Sendable {
        let date: String
        let amountMinor: Int64
        let currency: String
        let payee: String
        let purpose: String
        let category: String
    }

    static func makeSession(rows: [Row], contracts: [String], today: BankDate) -> LanguageModelSession {
        LanguageModelSession(
            model: .default,
            tools: [SpendingTool(rows: rows), ContractsTool(contracts: contracts)],
            instructions: """
            Du bist der Finanzassistent der App Talareno. Antworte in der Sprache der Frage (Deutsch oder Englisch), kurz und freundlich.
            Heute ist der \(today.description).
            Nenne Beträge ausschließlich so, wie die Werkzeuge sie liefern. Erfinde niemals Zahlen.
            Wenn die Werkzeuge keine passenden Daten finden, sage das ehrlich.
            Gib keine Anlage-, Steuer- oder Rechtsberatung.
            """
        )
    }

    struct SpendingTool: Tool {
        let rows: [Row]
        let name = "summeUmsaetze"
        let description = "Summiert Umsätze in einem Zeitraum, optional gefiltert nach Kategorie oder Empfänger. Liefert Ausgaben, Einnahmen und Anzahl."

        @Generable
        struct Arguments {
            @Guide(description: "Startdatum im Format JJJJ-MM-TT (inklusive)")
            var from: String
            @Guide(description: "Enddatum im Format JJJJ-MM-TT (inklusive)")
            var to: String
            @Guide(description: "Kategoriename wie Lebensmittel, Restaurant & Café, Mobilität – oder leer für alle")
            var category: String?
            @Guide(description: "Teil des Empfängernamens, z. B. Netflix – oder leer")
            var payee: String?
        }

        func call(arguments: Arguments) async throws -> String {
            let matching = rows.filter { row in
                row.date >= arguments.from && row.date <= arguments.to
                    && (arguments.category.map { !$0.isEmpty && row.category.localizedStandardContains($0) } ?? true)
                    && (arguments.payee.map { !$0.isEmpty && (row.payee.localizedStandardContains($0) || row.purpose.localizedStandardContains($0)) } ?? true)
            }
            let byCurrency = Dictionary(grouping: matching, by: \.currency)
            guard !byCurrency.isEmpty else { return "Keine Umsätze gefunden." }
            return byCurrency.map { code, rows in
                let currency = Currency(code: code) ?? .eur
                let expenses = Money(minorUnits: -rows.filter { $0.amountMinor < 0 }.reduce(0) { $0 + $1.amountMinor }, currency: currency)
                let income = Money(minorUnits: rows.filter { $0.amountMinor > 0 }.reduce(0) { $0 + $1.amountMinor }, currency: currency)
                return "\(rows.count) Umsätze, Ausgaben \(expenses.formatted()), Einnahmen \(income.formatted())"
            }.joined(separator: "; ")
        }
    }

    struct ContractsTool: Tool {
        let contracts: [String]
        let name = "vertraege"
        let description = "Listet erkannte Verträge und Abos mit Betrag, Rhythmus und nächster Fälligkeit."

        @Generable
        struct Arguments {}

        func call(arguments: Arguments) async throws -> String {
            contracts.isEmpty ? "Keine Verträge erkannt." : contracts.joined(separator: "\n")
        }
    }

    // MARK: Natural-language entry

    @Generable
    struct ExpenseDraft {
        @Guide(description: "Betrag in Euro als positive Zahl, z. B. 45.5")
        var amount: Double
        @Guide(description: "true wenn es eine Einnahme ist (z. B. Gehalt, Rückzahlung), sonst false")
        var isIncome: Bool
        @Guide(description: "Empfänger oder Händler, z. B. Aral – leer wenn unbekannt")
        var payee: String?
        @Guide(description: "Passende Kategorie: Lebensmittel, Restaurant & Café, Wohnen, Energie & Nebenkosten, Mobilität, Versicherungen, Abos & Verträge, Gesundheit, Freizeit, Shopping, Reisen, Bargeld, Sonstiges, Gehalt – oder leer")
        var category: String?
        @Guide(description: "Wie viele Tage in der Vergangenheit, 0 für heute, 1 für gestern")
        var daysAgo: Int
    }

    static func draft(from text: String) async throws -> ExpenseDraft {
        let session = LanguageModelSession(
            model: .default,
            instructions: "Lies aus dem Satz einen einzelnen Umsatz heraus. Erfinde nichts, was nicht im Satz steht."
        )
        return try await session.respond(to: text, generating: ExpenseDraft.self).content
    }
}
