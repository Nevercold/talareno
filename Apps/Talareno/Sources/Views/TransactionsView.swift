// SPDX-License-Identifier: MPL-2.0

import Importing
import Money
import Storage
import SwiftUI

struct TransactionsView: View {
    @Environment(AppModel.self) private var model
    @State private var accountFilter: UUID?

    private var visible: [TransactionRecord] {
        model.transactions.filter { accountFilter == nil || $0.accountID == accountFilter }
    }

    var body: some View {
        Group {
            if model.transactions.isEmpty {
                ContentUnavailableView {
                    Label("Noch keine Umsätze", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Importiere einen Kontoauszug (CSV oder CAMT) aus deinem Online-Banking oder trage einen Umsatz ein.")
                } actions: {
                    Button("Kontoauszug importieren") { model.isPresentingImport = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.accounts.isEmpty)
                }
            } else {
                TransactionList(transactions: visible)
            }
        }
        .navigationTitle("Umsätze")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Neuer Umsatz", systemImage: "plus") { model.isPresentingAddTransaction = true }
                    .disabled(model.accounts.isEmpty)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Importieren", systemImage: "square.and.arrow.down") { model.isPresentingImport = true }
            }
            if model.accounts.count > 1 {
                ToolbarItem(placement: .secondaryAction) {
                    Picker("Konto", selection: $accountFilter) {
                        Text("Alle Konten").tag(UUID?.none)
                        ForEach(model.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
            }
        }
        .banner(model)
    }
}

/// One account: its balance and only its transactions. Editing the account is a toolbar action.
struct AccountTransactionsView: View {
    @Environment(AppModel.self) private var model
    let accountID: UUID
    @State private var editing: Account?

    var body: some View {
        Group {
            if let account = model.account(accountID) {
                let transactions = model.transactions.filter { $0.accountID == accountID }
                if transactions.isEmpty {
                    ContentUnavailableView("Noch keine Umsätze", systemImage: "list.bullet.rectangle",
                                           description: Text("Für dieses Konto gibt es noch keine Umsätze."))
                } else {
                    TransactionList(transactions: transactions)
                        .safeAreaInset(edge: .top) {
                            if let balance = model.balances[accountID] {
                                HStack {
                                    Text("Kontostand").foregroundStyle(.secondary)
                                    Spacer()
                                    MoneyText(money: balance, showsSign: false, colorsIncome: false)
                                        .font(.title3.weight(.semibold))
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                                .background(.bar)
                            }
                        }
                }
            } else {
                ContentUnavailableView("Konto nicht gefunden", systemImage: "questionmark.folder")
            }
        }
        .navigationTitle(model.account(accountID)?.name ?? "")
        .toolbar {
            if let account = model.account(accountID) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Bearbeiten", systemImage: "pencil") { editing = account }
                }
            }
        }
        .sheet(item: $editing) { AccountEditor(account: $0) }
        .banner(model)
    }
}

/// Transactions grouped by day, newest first.
struct TransactionList: View {
    @Environment(AppModel.self) private var model
    let transactions: [TransactionRecord]

    private var days: [(String, [TransactionRecord])] {
        let grouped = Dictionary(grouping: transactions, by: \.bookingDate)
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!) }
    }

    var body: some View {
        List {
            ForEach(days, id: \.0) { day, entries in
                Section {
                    ForEach(entries) { transaction in
                        NavigationLink(value: transaction.id) {
                            TransactionRow(transaction: transaction)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Löschen", systemImage: "trash", role: .destructive) {
                                model.deleteTransaction(transaction.id)
                            }
                        }
                        .contextMenu {
                            CategoryMenu(transaction: transaction)
                            Button("Löschen", systemImage: "trash", role: .destructive) {
                                model.deleteTransaction(transaction.id)
                            }
                        }
                    }
                } header: {
                    Text(BankDate(isoString: day)?.date ?? Date(), format: .dateTime.weekday(.wide).day().month(.wide).year())
                }
            }
        }
        .navigationDestination(for: UUID.self) { id in
            TransactionDetailView(transactionID: id)
        }
    }
}

struct TransactionRow: View {
    @Environment(AppModel.self) private var model
    let transaction: TransactionRecord

    var body: some View {
        HStack(spacing: 12) {
            let category = model.category(transaction.categoryID)
            Image(systemName: category?.symbol ?? "questionmark.circle")
                .font(.body)
                .foregroundStyle(category == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.counterpartyName ?? transaction.purpose ?? "Umsatz")
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(category?.displayName ?? String(localized: "Ohne Kategorie"))
                    if transaction.isPending {
                        Text("· vorgemerkt")
                    }
                    if model.receiptCounts[transaction.id, default: 0] > 0 {
                        Image(systemName: "paperclip").accessibilityLabel("mit Beleg")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            MoneyText(money: transaction.amount)
        }
        .accessibilityElement(children: .combine)
    }
}

struct CategoryMenu: View {
    @Environment(AppModel.self) private var model
    let transaction: TransactionRecord

    var body: some View {
        Menu("Kategorie", systemImage: "tag") {
            ForEach(model.categories) { category in
                Button {
                    model.setCategory(category.id, for: transaction.id)
                } label: {
                    if category.id == transaction.categoryID {
                        Label(category.displayName, systemImage: "checkmark")
                    } else {
                        Text(category.displayName)
                    }
                }
            }
            Divider()
            Button("Ohne Kategorie") { model.setCategory(nil, for: transaction.id) }
        }
    }
}

struct TransactionDetailView: View {
    @Environment(AppModel.self) private var model
    let transactionID: UUID

    var body: some View {
        if let transaction = model.transactions.first(where: { $0.id == transactionID }) {
            Form {
                Section {
                    LabeledContent("Betrag") { MoneyText(money: transaction.amount) }
                    LabeledContent("Datum", value: (BankDate(isoString: transaction.bookingDate)?.date ?? Date()).formatted(date: .long, time: .omitted))
                    if let account = model.account(transaction.accountID) {
                        LabeledContent("Konto", value: account.name)
                    }
                    if transaction.isPending {
                        LabeledContent("Status", value: "Vorgemerkt")
                    }
                }
                Section("Gegenseite") {
                    LabeledContent("Name", value: transaction.counterpartyName ?? "–")
                    if let iban = transaction.counterpartyIBAN {
                        LabeledContent("IBAN", value: iban)
                            .textSelection(.enabled)
                    }
                }
                if transaction.purpose != nil || transaction.bookingText != nil {
                    Section("Verwendungszweck") {
                        if let purpose = transaction.purpose { Text(purpose).textSelection(.enabled) }
                        if let text = transaction.bookingText { Text(text).foregroundStyle(.secondary) }
                    }
                }
                Section("Kategorie") {
                    Picker("Kategorie", selection: Binding(
                        get: { transaction.categoryID },
                        set: { model.setCategory($0, for: transaction.id) }
                    )) {
                        Text("Ohne Kategorie").tag(UUID?.none)
                        ForEach(model.categories) { category in
                            Label(category.displayName, systemImage: category.symbol).tag(UUID?.some(category.id))
                        }
                    }
                }
                Section {
                    Picker("Steuerlich relevant", selection: Binding(
                        get: { transaction.taxTag.flatMap(TaxTag.init(rawValue:)) },
                        set: { model.setTaxTag($0, for: transaction.id) }
                    )) {
                        Text("Nein").tag(TaxTag?.none)
                        ForEach(TaxTag.allCases, id: \.self) { Text($0.title).tag(TaxTag?.some($0)) }
                    }
                } footer: {
                    Text("Markierte Umsätze landen im Steuer-Export unter Einstellungen › Backup & Export. Keine Steuerberatung.")
                }
                ReceiptsSection(transaction: transaction)
                Section {
                    LabeledContent("Quelle", value: transaction.source.title)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(transaction.counterpartyName ?? "Umsatz")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        } else {
            ContentUnavailableView("Umsatz gelöscht", systemImage: "trash")
        }
    }
}

extension TransactionRecord.Source {
    var title: String {
        switch self {
        case .manual: String(localized: "Manuell")
        case .csv: String(localized: "CSV-Import")
        case .camt: String(localized: "CAMT-Import")
        case .enableBanking: String(localized: "Bankverbindung")
        }
    }
}
