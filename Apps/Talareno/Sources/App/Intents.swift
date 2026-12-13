// SPDX-License-Identifier: MPL-2.0

import AppIntents
import Importing
import Money
import Storage

/// One model instance for the app and its intents (intents run in the app process).
@MainActor
enum AppDependencies {
    static let model = AppModel.live()
}

/// "Ausgabe erfassen" – from Siri, Shortcuts, Spotlight or the Action button, in seconds (docs/architecture.md).
struct AddExpenseIntent: AppIntent {
    static let title: LocalizedStringResource = "Ausgabe erfassen"
    static let description = IntentDescription("Trägt eine Ausgabe in dein erstes Konto ein. Die Kategorie wird automatisch vorgeschlagen.")

    @Parameter(title: "Betrag", description: "Betrag in Euro, z. B. 12,50", inclusiveRange: (0.01, 1_000_000))
    var amount: Double

    @Parameter(title: "Empfänger")
    var payee: String?

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$amount) € für \(\.$payee) erfassen")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppDependencies.model
        guard let account = model.accounts.first else {
            return .result(dialog: "Lege in Talareno zuerst ein Konto an.")
        }
        // Double → Decimal via string keeps "12.5" exact instead of 12.4999…
        guard let decimal = Decimal(string: String(format: "%.2f", amount), locale: Locale(identifier: "en_US_POSIX")),
              let money = try? Money(-decimal, currency: account.currency)
        else {
            return .result(dialog: "Dieser Betrag konnte nicht gelesen werden.")
        }
        model.addTransaction(TransactionRecord(accountID: account.id, bookingDate: .today, amount: money, counterpartyName: payee))
        let absolute = (try? money.negated()) ?? money
        return .result(dialog: "\(absolute.formatted()) erfasst\(payee.map { " für \($0)" } ?? "").")
    }
}

/// Opens the quick-entry sheet in the app.
struct OpenAddTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "Neuen Umsatz eintragen"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDependencies.model.isPresentingAddTransaction = true
        return .result()
    }
}

/// Speaks the month-end forecast. Respects discreet mode: no amounts are read aloud then.
struct MonthEndForecastIntent: AppIntent {
    static let title: LocalizedStringResource = "Kontostand am Monatsende"

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppDependencies.model
        model.refresh()
        if UserDefaults.standard.bool(forKey: "discreetMode") {
            return .result(dialog: "Beträge sind in Talareno verborgen. Öffne die App, um sie zu sehen.")
        }
        guard let forecast = model.forecast else {
            return .result(dialog: "Für eine Prognose brauche ich zuerst Umsätze.")
        }
        return .result(dialog: "Am Monatsende voraussichtlich \(forecast.projectedBalance.formatted()). Noch \(forecast.upcoming.count) feste Zahlungen erwartet.")
    }
}

struct TalarenoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddExpenseIntent(),
            phrases: [
                "Ausgabe in \(.applicationName) erfassen",
                "\(.applicationName) Ausgabe",
            ],
            shortTitle: "Ausgabe erfassen",
            systemImageName: "eurosign.circle"
        )
        AppShortcut(
            intent: MonthEndForecastIntent(),
            phrases: [
                "Wie viel bleibt bis Monatsende in \(.applicationName)",
                "\(.applicationName) Prognose",
            ],
            shortTitle: "Prognose",
            systemImageName: "chart.line.downtrend.xyaxis"
        )
        AppShortcut(
            intent: OpenAddTransactionIntent(),
            phrases: ["Neuer Umsatz in \(.applicationName)"],
            shortTitle: "Neuer Umsatz",
            systemImageName: "square.and.pencil"
        )
    }
}
