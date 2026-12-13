// SPDX-License-Identifier: MPL-2.0

import CoreImage.CIFilterBuiltins
import Importing
import Money
import Splitting
import Storage
import SwiftUI

struct GroupDetailView: View {
    @Environment(AppModel.self) private var model
    let groupID: UUID

    @State private var addingExpense = false
    @State private var editingExpense: GroupExpense?
    @State private var showsMembers = false
    @State private var payment: Transfer?

    var body: some View {
        if let detail = model.groupStore.detail(groupID) {
            List {
                SettleUpSection(detail: detail, onPay: { payment = $0 })
                Section {
                    if detail.expenses.isEmpty {
                        Text("Noch keine Ausgaben. Tippe auf + und trage die erste ein.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(detail.expenses) { expense in
                        Button { editingExpense = expense } label: { ExpenseRow(expense: expense, detail: detail) }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button("Löschen", systemImage: "trash", role: .destructive) { model.groupStore.setDeleted(true, expense: expense) }
                            }
                    }
                } header: {
                    HStack {
                        Text("Ausgaben")
                        Spacer()
                        MoneyText(money: detail.total, showsSign: false, colorsIncome: false).font(.footnote)
                    }
                }
                if !detail.trash.isEmpty {
                    Section("Papierkorb") {
                        ForEach(detail.trash) { expense in
                            HStack {
                                ExpenseRow(expense: expense, detail: detail).opacity(0.6)
                                Button("Wiederherstellen", systemImage: "arrow.uturn.backward") { model.groupStore.setDeleted(false, expense: expense) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle(detail.group.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Ausgabe", systemImage: "plus") { addingExpense = true }
                        .disabled(detail.members.isEmpty)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Mitglieder & Einladen", systemImage: "person.badge.plus") { showsMembers = true }
                }
            }
            .sheet(isPresented: $addingExpense) { GroupExpenseEditor(detail: detail, expense: nil) }
            .sheet(item: $editingExpense) { GroupExpenseEditor(detail: detail, expense: $0) }
            .sheet(isPresented: $showsMembers) { GroupMembersView(groupID: groupID) }
            .sheet(item: Binding(get: { payment.map(IdentifiedTransfer.init) }, set: { payment = $0?.transfer })) { item in
                PaymentSheet(detail: detail, transfer: item.transfer)
            }
            .banner(model)
        } else {
            ContentUnavailableView("Gruppe nicht gefunden", systemImage: "person.3")
        }
    }
}

struct IdentifiedTransfer: Identifiable {
    let transfer: Transfer
    var id: String { "\(transfer.from)-\(transfer.to)-\(transfer.amount.minorUnits)" }
}

/// Signature view: who pays whom how much – few clear arrows instead of a table of debts.
struct SettleUpSection: View {
    let detail: GroupStore.Detail
    let onPay: (Transfer) -> Void

    var body: some View {
        Section {
            if detail.transfers.isEmpty {
                Label(detail.expenses.isEmpty ? "Noch nichts aufzuteilen" : "Alles ausgeglichen", systemImage: "checkmark.seal")
                    .foregroundStyle(.secondary)
            }
            ForEach(detail.transfers, id: \.self) { transfer in
                Button { onPay(transfer) } label: {
                    HStack(spacing: 8) {
                        Text(detail.member(transfer.from)?.name ?? "?").fontWeight(.medium).lineLimit(1)
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(detail.member(transfer.to)?.name ?? "?").fontWeight(.medium).lineLimit(1)
                        Spacer()
                        MoneyText(money: transfer.amount, showsSign: false, colorsIncome: false)
                            .font(.headline)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(detail.member(transfer.from)?.name ?? "") zahlt \(detail.member(transfer.to)?.name ?? "") \(transfer.amount.formatted())")
            }
        } header: {
            Text("Ausgleich")
        } footer: {
            if !detail.transfers.isEmpty {
                Text("Die wenigsten Überweisungen, mit denen alle quitt sind. Tippe auf eine Zahlung, um sie zu begleichen.")
            }
        }
    }
}

struct ExpenseRow: View {
    let expense: GroupExpense
    let detail: GroupStore.Detail

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.title)
                Text("\(detail.member(expense.payerID)?.name ?? "?") hat bezahlt · \(BankDate(isoString: expense.date)?.date.formatted(.dateTime.day().month()) ?? expense.date)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let author = detail.member(expense.createdByID), author.id != expense.payerID {
                    Text("eingetragen von \(author.name)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            MoneyText(money: expense.amount, showsSign: false, colorsIncome: false)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Settle one transfer: GiroCode for the recipient's IBAN (if known), then mark as paid.
struct PaymentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let detail: GroupStore.Detail
    let transfer: Transfer

    private var recipient: GroupMember? { detail.member(transfer.to) }

    private var giroCode: String? {
        guard let recipient, let iban = recipient.iban else { return nil }
        return try? GiroCode.payload(name: recipient.name, iban: iban, amount: transfer.amount, reference: "\(detail.group.name) (Talareno)")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Von", value: detail.member(transfer.from)?.name ?? "?")
                    LabeledContent("An", value: recipient?.name ?? "?")
                    LabeledContent("Betrag") { MoneyText(money: transfer.amount, showsSign: false, colorsIncome: false) }
                }
                if let giroCode, let image = QRCode.image(giroCode) {
                    Section {
                        Image(decorative: image, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 240)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("GiroCode für die Überweisung")
                    } header: {
                        Text("Mit der Banking-App scannen")
                    } footer: {
                        Text("Der GiroCode füllt Empfänger, IBAN, Betrag und Verwendungszweck in deiner Banking-App aus.")
                    }
                } else if transfer.amount.currency.code == "EUR" {
                    Section {
                        Text("\(recipient?.name ?? "Die Person") hat noch keine IBAN hinterlegt. Mit IBAN zeigt Talareno hier einen GiroCode zum Scannen an.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Als bezahlt markieren") {
                        model.groupStore.recordPayment(transfer, in: detail.group.id)
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Ausgleichen")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

enum QRCode {
    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
