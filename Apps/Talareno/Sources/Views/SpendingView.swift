// SPDX-License-Identifier: MPL-2.0

import Charts
import Money
import Storage
import SwiftUI

/// Budgets and spending of the current month by category.
/// Progress is shown as bar *and* text ("120 € von 300 €"), never by colour alone (HIG charts.md).
struct SpendingView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("discreetMode") private var discreet = false
    @State private var editing: BudgetDraft?

    struct BudgetDraft: Identifiable {
        let id = UUID()
        var categoryID: UUID?
        var amountText: String
        var existingBudgetID: UUID?
    }

    private struct Row: Identifiable {
        let id: String
        let categoryID: UUID?
        let name: String
        let symbol: String
        let money: Money
    }

    private var rows: [Row] {
        model.monthTotals
            .filter { $0.currencyCode == model.primaryCurrency.code }
            .map { total in
                let category = model.category(total.categoryID)
                return Row(
                    id: total.categoryID?.uuidString ?? "none",
                    categoryID: total.categoryID,
                    name: category?.displayName ?? String(localized: "Ohne Kategorie"),
                    symbol: category?.symbol ?? "questionmark.circle",
                    money: Money(minorUnits: -total.totalMinor, currency: model.primaryCurrency)
                )
            }
            .sorted { $0.money.minorUnits > $1.money.minorUnits }
    }

    var body: some View {
        List {
            budgetSection
            SavingsGoalsSection()
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("Diesen Monat noch keine Ausgaben", systemImage: "chart.bar")
                } description: {
                    Text("Sobald Umsätze da sind, siehst du hier, wofür dein Geld ausgegeben wird.")
                }
                .listRowBackground(Color.clear)
            } else {
                spendingSection
            }
        }
        .navigationTitle("Budgets")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Budget festlegen", systemImage: "plus") {
                    editing = BudgetDraft(categoryID: nil, amountText: "")
                }
            }
        }
        .sheet(item: $editing) { draft in
            BudgetEditor(draft: draft)
        }
        .banner(model)
    }

    @ViewBuilder private var budgetSection: some View {
        if model.budgetStatus.isEmpty {
            Section {
                Button {
                    editing = BudgetDraft(categoryID: nil, amountText: "")
                } label: {
                    Label("Monatliches Budget für eine Kategorie festlegen", systemImage: "gauge.with.dots.needle.50percent")
                }
            } footer: {
                Text("Zum Beispiel 300 € für Lebensmittel. Talareno zeigt dir, wie viel davon noch übrig ist.")
            }
        } else {
            Section("Budgets im \(model.today.date.formatted(.dateTime.month(.wide)))") {
                ForEach(model.budgetStatus.sorted { $0.progress > $1.progress }) { status in
                    Button {
                        editing = BudgetDraft(
                            categoryID: status.budget.categoryID,
                            amountText: status.budget.limit.amount.formatted(.number.precision(.fractionLength(0...2))),
                            existingBudgetID: status.budget.id
                        )
                    } label: {
                        BudgetRow(status: status, category: model.category(status.budget.categoryID), discreet: discreet)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Löschen", systemImage: "trash", role: .destructive) { model.deleteBudget(status.budget.id) }
                    }
                }
            }
        }
    }

    private var spendingSection: some View {
        Section("Ausgaben nach Kategorie") {
            if let total = try? Money.sum(rows.map(\.money), currency: model.primaryCurrency) {
                LabeledContent("Gesamt im \(model.today.date.formatted(.dateTime.month(.wide)))") {
                    MoneyText(money: total, showsSign: false, colorsIncome: false)
                        .font(.title3.weight(.semibold))
                }
            }
            Chart(rows) { row in
                BarMark(x: .value("Betrag", row.money.amount.doubleValue), y: .value("Kategorie", row.name))
                    .foregroundStyle(.tint)
                    .accessibilityLabel(row.name)
                    .accessibilityValue(discreet ? "verborgen" : row.money.formatted())
            }
            .chartXAxis(discreet ? .hidden : .automatic)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisValueLabel(horizontalSpacing: 8)
                }
            }
            .frame(height: CGFloat(max(rows.count, 3)) * 34)
            .accessibilityLabel("Ausgaben nach Kategorie")
            ForEach(rows) { row in
                HStack {
                    Label(row.name, systemImage: row.symbol)
                    Spacer()
                    MoneyText(money: row.money, showsSign: false, colorsIncome: false)
                }
            }
        }
    }
}

struct BudgetRow: View {
    let status: BudgetStatus
    let category: TransactionCategory?
    let discreet: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(category?.displayName ?? String(localized: "Kategorie"), systemImage: category?.symbol ?? "tag")
                Spacer()
                if status.isOver {
                    Label("überschritten", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            ProgressView(value: min(status.progress, 1))
                .tint(status.isOver ? .orange : .accentColor)
            Text(discreet ? "•••" : "\(status.spent.formatted()) von \(status.budget.limit.formatted()) · \(status.isOver ? "über Budget" : "\(status.remaining.formatted()) übrig")")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct BudgetEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: SpendingView.BudgetDraft

    private var limit: Money? {
        guard let value = AmountInput.parse(draft.amountText), value > 0 else { return nil }
        return try? Money(value, currency: model.primaryCurrency)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Kategorie", selection: $draft.categoryID) {
                    Text("Bitte wählen").tag(UUID?.none)
                    ForEach(model.categories.filter { $0.kind == .expense }) { category in
                        Text(category.displayName).tag(UUID?.some(category.id))
                    }
                }
                TextField("Betrag pro Monat", text: $draft.amountText, prompt: Text("z. B. 300"))
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                if draft.existingBudgetID != nil {
                    Button("Budget löschen", role: .destructive) {
                        if let id = draft.existingBudgetID { model.deleteBudget(id) }
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.existingBudgetID == nil ? "Neues Budget" : "Budget")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        if let categoryID = draft.categoryID, let limit { model.setBudget(limit, for: categoryID) }
                        dismiss()
                    }
                    .disabled(draft.categoryID == nil || limit == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Search across all transactions (payee, purpose, IBAN, amount).
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var results: [TransactionRecord] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        return model.transactions.filter { transaction in
            [transaction.counterpartyName, transaction.purpose, transaction.counterpartyIBAN, transaction.note, transaction.amount.formatted()]
                .compactMap { $0 }
                .contains { $0.localizedStandardContains(text) }
        }
    }

    var body: some View {
        Group {
            if query.isEmpty {
                ContentUnavailableView("Umsätze durchsuchen", systemImage: "magnifyingglass", description: Text("Suche nach Empfänger, Verwendungszweck, IBAN oder Betrag."))
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                TransactionList(transactions: results)
            }
        }
        .navigationTitle("Suche")
        .searchable(text: $query, prompt: "Empfänger, Zweck, Betrag")
    }
}
