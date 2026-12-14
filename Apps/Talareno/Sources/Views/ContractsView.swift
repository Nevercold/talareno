// SPDX-License-Identifier: MPL-2.0

import Insights
import Money
import SwiftUI

/// Contracts and subscriptions detected from recurring payments.
struct ContractsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.recurring.isEmpty {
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
                    Section("Alle Verträge und Abos") {
                        ForEach(model.recurring) { ContractRow(payment: $0) }
                    }
                }
            }
        }
        .navigationTitle("Verträge")
        .banner(model)
    }
}

struct ContractRow: View {
    let payment: RecurringPayment
    @State private var showsLetter = false

    var body: some View {
        content
            .contextMenu {
                Button("Kündigung entwerfen", systemImage: "doc.text") { showsLetter = true }
            }
            .swipeActions {
                Button("Kündigen", systemImage: "doc.text") { showsLetter = true }
                    .tint(.orange)
            }
            .sheet(isPresented: $showsLetter) { CancellationLetterView(payment: payment) }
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
