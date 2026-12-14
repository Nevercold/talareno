// SPDX-License-Identifier: MPL-2.0

import Insights
import Money
import Storage
import SwiftUI

/// Contracts and subscriptions detected from recurring payments.
struct ContractsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.recurring.isEmpty && model.hiddenContracts.isEmpty {
                ContentUnavailableView {
                    Label("Noch keine Verträge erkannt", systemImage: "repeat")
                } description: {
                    Text("Talareno erkennt Abos und Verträge automatisch, sobald eine Zahlung mindestens dreimal regelmäßig vorkommt (jährliche ab zweimal).")
                }
            } else {
                List {
                    if let fixed = model.monthlyFixedCosts {
                        Section {
                            LabeledContent("Fixkosten pro Monat") {
                                MoneyText(money: fixed, showsSign: false, colorsIncome: false)
                                    .font(.title3.weight(.semibold))
                            }
                        } footer: {
                            Text("Jährliche und quartalsweise Zahlungen sind auf den Monat umgerechnet.")
                        }
                    }
                    let increases = model.recurring.filter { $0.priceIncrease != nil }
                    if !increases.isEmpty {
                        Section("Preiserhöhungen") {
                            ForEach(increases) { ContractRow(payment: $0) }
                        }
                    }
                    Section {
                        ForEach(model.recurring) { ContractRow(payment: $0) }
                    } header: {
                        Text("Alle Verträge und Abos")
                    } footer: {
                        Text("Tippe einen Vertrag an, um ihn umzubenennen, einer Kategorie zuzuordnen oder auszublenden.")
                    }
                    if !model.hiddenContracts.isEmpty {
                        Section {
                            ForEach(model.hiddenContracts) { ContractRow(payment: $0, isHidden: true) }
                        } header: {
                            Text("Ausgeblendet")
                        } footer: {
                            Text("Zählen nicht zu den Fixkosten und nicht zur Monatsprognose.")
                        }
                    }
                }
            }
        }
        .navigationTitle("Verträge")
        .banner(model)
    }
}

struct ContractRow: View {
    @Environment(AppModel.self) private var model
    let payment: RecurringPayment
    var isHidden = false
    @State private var showsLetter = false
    @State private var showsEditor = false

    var body: some View {
        Button { showsEditor = true } label: { content.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Bearbeiten", systemImage: "pencil") { showsEditor = true }
                Button("Kündigung entwerfen", systemImage: "doc.text") { showsLetter = true }
                hideButton
            }
            .swipeActions {
                hideButton.tint(.gray)
                Button("Kündigen", systemImage: "doc.text") { showsLetter = true }
                    .tint(.orange)
            }
            .sheet(isPresented: $showsLetter) { CancellationLetterView(payment: payment) }
            .sheet(isPresented: $showsEditor) { ContractEditor(payment: payment, isHidden: isHidden) }
    }

    private var hideButton: some View {
        Button(isHidden ? "Einblenden" : "Kein Vertrag", systemImage: isHidden ? "eye" : "eye.slash") {
            model.updateContract(payment, name: model.contractSettingName(payment), hidden: !isHidden)
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.displayName)
                Text("\(payment.cadence.title) · nächste am \(payment.nextExpectedDate.date.formatted(.dateTime.day().month()))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let increase = payment.priceIncrease {
                    Label("Teurer geworden: +\(increase.formatted())", systemImage: "arrow.up.right")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            MoneyText(money: payment.lastAmount)
        }
        .accessibilityElement(children: .combine)
    }
}

extension RecurringPayment.Cadence {
    var title: String {
        switch self {
        case .weekly: String(localized: "Wöchentlich")
        case .monthly: String(localized: "Monatlich")
        case .quarterly: String(localized: "Vierteljährlich")
        case .halfYearly: String(localized: "Halbjährlich")
        case .yearly: String(localized: "Jährlich")
        }
    }
}

/// Rename a contract, put its bookings into a category, or hide it.
struct ContractEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let payment: RecurringPayment
    @State var isHidden: Bool
    @State private var name = ""
    @State private var categoryID: UUID?
    @State private var initialCategoryID: UUID?
    @State private var showsLetter = false

    private var bookings: [TransactionRecord] {
        let ids = Set(payment.transactionIDs)
        return model.transactions.filter { ids.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(payment.displayName))
                    Picker("Kategorie", selection: $categoryID) {
                        Text("Ohne Kategorie").tag(UUID?.none)
                        ForEach(model.categories) { Text($0.displayName).tag(UUID?.some($0.id)) }
                    }
                } footer: {
                    Text("Die Kategorie gilt für alle bisherigen Zahlungen; neue ordnet Talareno danach genauso ein.")
                }
                Section {
                    LabeledContent("Betrag") { MoneyText(money: payment.lastAmount) }
                    LabeledContent("Rhythmus", value: payment.cadence.title)
                    LabeledContent("Nächste Zahlung", value: payment.nextExpectedDate.date.formatted(date: .abbreviated, time: .omitted))
                    Button("Kündigung entwerfen", systemImage: "doc.text") { showsLetter = true }
                }
                Section {
                    Toggle("Kein Vertrag", isOn: $isHidden)
                } footer: {
                    Text("Blendet die Zahlung aus den Verträgen, den Fixkosten und der Monatsprognose aus – etwa bei regelmäßigen Überweisungen an Freunde.")
                }
                Section("Zahlungen") {
                    ForEach(bookings) { TransactionRow(transaction: $0) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(payment.displayName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern", action: save) }
            }
            .sheet(isPresented: $showsLetter) { CancellationLetterView(payment: payment) }
            .onAppear {
                name = model.contractSettingName(payment) ?? ""
                categoryID = Self.commonCategory(of: bookings)
                initialCategoryID = categoryID
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }

    private static func commonCategory(of bookings: [TransactionRecord]) -> UUID? {
        // The newest booking's category stands for the contract.
        bookings.max { $0.bookingDate < $1.bookingDate }?.categoryID
    }

    private func save() {
        if categoryID != initialCategoryID { model.setCategory(categoryID, for: payment) }
        model.updateContract(payment, name: name, hidden: isHidden)
        dismiss()
    }
}
