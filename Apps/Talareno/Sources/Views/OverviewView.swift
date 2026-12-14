// SPDX-License-Identifier: MPL-2.0

import Charts
import Importing
import Insights
import Money
import Storage
import SwiftUI

/// Home screen. Its single job: "Wie stehe ich – und wie stehe ich am Monatsende?"
/// Signature element: the month-end forecast line (docs/architecture.md).
struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("discreetMode") private var discreet = false
    @State private var editingAccount: Account?
    @State private var showsSettings = false
    @State private var showsAsk = false

    var body: some View {
        List {
            if model.accounts.isEmpty {
                emptyState
            } else {
                summarySection
                forecastSection
                accountsSection
                if model.netWorth.liabilities.isPositive || model.accounts.count > 2 { netWorthSection }
                if !model.duplicates.isEmpty { duplicatesSection }
            }
        }
        .navigationTitle("Übersicht")
        .toolbar { toolbar }
        .sheet(item: $editingAccount) { account in
            AccountEditor(account: account)
        }
        #if os(iOS)
        .sheet(isPresented: $showsSettings) {
            NavigationStack { SettingsView() }
        }
        #endif
        .sheet(isPresented: $showsAsk) { AskView() }
        .refreshable { model.refresh() }
        .banner(model)
    }

    // MARK: Sections

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Willkommen bei Talareno", systemImage: "chart.line.uptrend.xyaxis")
        } description: {
            Text("Lege ein Konto an und importiere einen Kontoauszug als CSV oder CAMT – oder sieh dir die App mit Beispieldaten an.")
        } actions: {
            Button("Konto anlegen") { editingAccount = Account(name: "") }
                .buttonStyle(.borderedProminent)
            Button("Beispieldaten ansehen") { model.loadDemoData() }
        }
        .listRowBackground(Color.clear)
    }

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kontostand gesamt")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let total = model.totalBalance {
                    MoneyText(money: total, showsSign: false, colorsIncome: false)
                        .font(.largeTitle.weight(.semibold))
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var forecastSection: some View {
        if let forecast = model.forecast {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Am \(forecast.endOfMonth.date.formatted(.dateTime.day().month(.wide)))")
                            .foregroundStyle(.secondary)
                        Spacer()
                        MoneyText(money: forecast.projectedBalance, showsSign: false, colorsIncome: false)
                            .font(.title3.weight(.semibold))
                    }
                    ForecastChart(forecast: forecast, discreet: discreet)
                        .frame(height: 120)
                }
                .padding(.vertical, 4)

                ForEach(forecast.upcoming, id: \.self) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name)
                            Text(item.date.date, format: .dateTime.day().month())
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        MoneyText(money: item.amount)
                    }
                }
            } header: {
                Text("Bis Monatsende")
            } footer: {
                if forecast.upcoming.isEmpty {
                    Text("Keine wiederkehrenden Zahlungen mehr in diesem Monat erwartet.")
                } else {
                    Text("Erwartet aus erkannten Verträgen und Abos.")
                }
            }
        }
    }

    private var accountsSection: some View {
        Section("Konten") {
            ForEach(model.accounts) { account in
                NavigationLink {
                    AccountTransactionsView(accountID: account.id)
                } label: {
                    HStack {
                        Image(systemName: account.kind.symbol)
                            .foregroundStyle(.tint)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(account.name).foregroundStyle(.primary)
                            if let bank = account.bankName {
                                Text(account.includeInTotal ? bank : String(localized: "\(bank) · nicht in Summe"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if !account.includeInTotal {
                                Text("Nicht in Summe").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let balance = model.balances[account.id] {
                            MoneyText(money: balance, showsSign: false, colorsIncome: false)
                                .foregroundStyle(account.includeInTotal ? .primary : .secondary)
                        }
                    }
                }
                .contextMenu {
                    Button("Konto bearbeiten", systemImage: "pencil") { editingAccount = account }
                }
            }
        }
    }

    private var netWorthSection: some View {
        Section {
            LabeledContent("Vermögen") { MoneyText(money: model.netWorth.assets, showsSign: false, colorsIncome: false) }
            LabeledContent("Schulden") { MoneyText(money: model.netWorth.liabilities, showsSign: false, colorsIncome: false) }
            LabeledContent("Nettovermögen") {
                MoneyText(money: model.netWorth.total, showsSign: false, colorsIncome: false).fontWeight(.semibold)
            }
        } header: {
            Text("Vermögen")
        } footer: {
            Text("Kredite und Kreditkarten zählen als Schulden. Depots trägst du als Konto mit aktuellem Wert ein.")
        }
    }

    private var duplicatesSection: some View {
        Section {
            ForEach(model.duplicates, id: \.self) { finding in
                Label {
                    VStack(alignment: .leading) {
                        Text("Möglicherweise doppelt abgebucht")
                        Text("\(finding.payee) · \(finding.amount.formatted())")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.2")
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Hinweise")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu("Hinzufügen", systemImage: "plus") {
                Button("Umsatz", systemImage: "square.and.pencil") { model.isPresentingAddTransaction = true }
                    .disabled(model.accounts.isEmpty)
                Button("Konto", systemImage: "building.columns") { editingAccount = Account(name: "") }
                Button("Kontoauszug importieren", systemImage: "square.and.arrow.down") { model.isPresentingImport = true }
            }
        }
        // Task-specific option lives in the screen it affects (HIG settings.md). On the Mac it sits
        // next to "+" instead of the centre of the toolbar and is also in the View menu (⇧⌘H).
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: $discreet) {
                Label(discreet ? "Beträge zeigen" : "Beträge verbergen", systemImage: discreet ? "eye.slash" : "eye")
            }
            .help(discreet ? "Beträge zeigen" : "Beträge verbergen")
            .onChange(of: discreet) { model.writeWidgetSnapshot() }
        }
        if !model.transactions.isEmpty, AIAssistant.unavailableReason == nil || AIAssistant.availability != .unavailable(.deviceNotEligible) {
            ToolbarItem(placement: .secondaryAction) {
                Button("Fragen an deine Finanzen", systemImage: "apple.intelligence") { showsAsk = true }
            }
        }
        #if os(iOS)
        ToolbarItem(placement: .secondaryAction) {
            Button("Einstellungen", systemImage: "gearshape") { showsSettings = true }
        }
        #endif
    }
}

/// Calm step line from today's balance to the projected month-end balance.
struct ForecastChart: View {
    let forecast: MonthEndForecast
    let discreet: Bool

    private struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let balance: Double
    }

    private var points: [Point] {
        var running = forecast.currentBalance
        var result = [Point(date: forecast.today.date, balance: running.amount.doubleValue)]
        for item in forecast.upcoming {
            running = (try? running.adding(item.amount)) ?? running
            result.append(Point(date: item.date.date, balance: running.amount.doubleValue))
        }
        result.append(Point(date: forecast.endOfMonth.date, balance: running.amount.doubleValue))
        return result
    }

    var body: some View {
        Chart(points) { point in
            LineMark(x: .value("Datum", point.date), y: .value("Kontostand", point.balance))
                .interpolationMethod(.stepEnd)
                .foregroundStyle(.tint)
            AreaMark(x: .value("Datum", point.date), y: .value("Kontostand", point.balance))
                .interpolationMethod(.stepEnd)
                .foregroundStyle(.tint.opacity(0.12))
        }
        .chartYAxis(discreet ? .hidden : .automatic)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisValueLabel(format: .dateTime.day())
            }
        }
        .accessibilityLabel("Kontostandprognose bis Monatsende")
        .accessibilityValue(discreet ? "Beträge verborgen" : "Von \(forecast.currentBalance.formatted()) auf \(forecast.projectedBalance.formatted())")
    }
}

extension Account.Kind {
    var symbol: String {
        switch self {
        case .checking: "building.columns"
        case .savings: "banknote"
        case .creditCard: "creditcard"
        case .cash: "dollarsign.circle"
        case .depot: "chart.line.uptrend.xyaxis"
        case .loan: "arrow.down.circle"
        case .other: "tray"
        }
    }

    var title: String {
        switch self {
        case .checking: String(localized: "Girokonto")
        case .savings: String(localized: "Sparkonto")
        case .creditCard: String(localized: "Kreditkarte")
        case .cash: String(localized: "Bargeld")
        case .depot: String(localized: "Depot")
        case .loan: String(localized: "Kredit")
        case .other: String(localized: "Sonstiges")
        }
    }
}

extension Decimal {
    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }
}
