// SPDX-License-Identifier: MPL-2.0

import Charts
import Importing
import Money
import Splitting
import Storage
import SwiftUI

/// Trip review: totals, per day, who paid and who consumed what, categories. Numbers come from
/// `TripSummary` (computed, never estimated).
struct TripReviewView: View {
    @Environment(\.dismiss) private var dismiss
    let detail: GroupStore.Detail

    var body: some View {
        NavigationStack {
            Form {
                if let summary = detail.summary {
                    Section {
                        LabeledContent("Gesamt") { MoneyText(money: summary.total, showsSign: false, colorsIncome: false).font(.headline) }
                        if summary.days > 0 {
                            LabeledContent("Zeitraum", value: period(summary))
                            LabeledContent("Pro Tag") { MoneyText(money: summary.perDay, showsSign: false, colorsIncome: false) }
                        }
                        LabeledContent("Ausgaben", value: "\(summary.expenseCount)")
                        if let biggest = summary.biggest {
                            LabeledContent("Größte Ausgabe") {
                                VStack(alignment: .trailing) {
                                    MoneyText(money: biggest.amount, showsSign: false, colorsIncome: false)
                                    Text(biggest.title).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if summary.byCategory.count > 1 || summary.byCategory.first?.key != nil {
                        Section("Nach Kategorie") {
                            Chart(summary.byCategory, id: \.key) { entry in
                                BarMark(x: .value("Betrag", entry.amount.amount), y: .value("Kategorie", categoryTitle(entry.key)))
                                    .annotation(position: .trailing) {
                                        Text(entry.amount.formatted()).font(.caption2).foregroundStyle(.secondary)
                                    }
                            }
                            .chartXAxis(.hidden)
                            .frame(height: CGFloat(max(summary.byCategory.count, 1)) * 36)
                            .accessibilityElement(children: .combine)
                            ForEach(summary.byCategory, id: \.key) { entry in
                                LabeledContent(categoryTitle(entry.key)) { MoneyText(money: entry.amount, showsSign: false, colorsIncome: false) }
                            }
                        }
                    }

                    Section {
                        ForEach(detail.people) { member in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(member.name).font(.headline)
                                LabeledContent("Bezahlt") { MoneyText(money: summary.paid[member.id] ?? .zero(detail.group.currency), showsSign: false, colorsIncome: false) }
                                LabeledContent("Verbraucht") { MoneyText(money: summary.consumed[member.id] ?? .zero(detail.group.currency), showsSign: false, colorsIncome: false) }
                            }
                            .font(.callout)
                        }
                    } header: {
                        Text("Pro Person")
                    } footer: {
                        Text("„Verbraucht“ ist der eigene Anteil an allen Ausgaben. Der Ausgleich gleicht die Differenz aus.")
                    }
                } else {
                    Text("Der Rückblick konnte nicht berechnet werden.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Rückblick: \(detail.group.name)")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }

    private func period(_ summary: TripSummary) -> String {
        let first = summary.firstDate.flatMap(BankDate.init(isoString:))?.date.formatted(.dateTime.day().month()) ?? ""
        let last = summary.lastDate.flatMap(BankDate.init(isoString:))?.date.formatted(.dateTime.day().month().year()) ?? ""
        return summary.days == 1 ? last : "\(first) – \(last) (\(summary.days) Tage)"
    }

    private func categoryTitle(_ key: String?) -> String {
        key.flatMap(GroupCategory.init(rawValue:))?.title ?? "Ohne Kategorie"
    }
}

/// Pay money into the shared pot ("Reisekasse").
struct PotDepositSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let detail: GroupStore.Detail
    @State private var memberID: UUID?
    @State private var amountText = ""

    private var amount: Money? {
        guard let value = AmountInput.parse(amountText), value > 0 else { return nil }
        return try? Money(value, currency: detail.group.currency)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Wer zahlt ein", selection: $memberID) {
                    ForEach(detail.people) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                TextField("Betrag", text: $amountText, prompt: Text("0,00"))
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            }
            .formStyle(.grouped)
            .navigationTitle("In die Kasse")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        guard let amount, let memberID, let pot = detail.pot else { return }
                        model.groupStore.recordPayment(Transfer(from: memberID, to: pot.id, amount: amount), in: detail.group.id)
                        dismiss()
                    }
                    .disabled(amount == nil || memberID == nil)
                }
            }
            .onAppear { memberID = detail.local?.myMemberID ?? detail.people.first?.id }
        }
        .presentationDetents([.medium])
    }
}
