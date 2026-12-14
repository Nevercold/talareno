// SPDX-License-Identifier: MPL-2.0

import Importing
import Money
import Storage
import SwiftUI

/// Quick entry. Goal: under five seconds (docs/architecture.md). Medium detent, amount field focused,
/// Cancel paired with Save (HIG sheets.md › Best practices).
struct AddTransactionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Direction: String, CaseIterable, Identifiable {
        case expense = "Ausgabe"
        case income = "Einnahme"
        var id: Self { self }
    }

    @State private var amountText = ""
    @State private var direction: Direction = .expense
    @State private var payee = ""
    @State private var date = Date()
    @State private var accountID: UUID?
    @State private var categoryID: UUID?
    @FocusState private var amountFocused: Bool
    @State private var sentence = ""
    @State private var isFilling = false
    @State private var fillHint: String?

    private var account: Account? {
        model.accounts.first { $0.id == accountID } ?? model.accounts.first
    }

    private var amount: Money? {
        guard let account, let value = AmountInput.parse(amountText), value > 0 else { return nil }
        return try? Money(direction == .expense ? -value : value, currency: account.currency)
    }

    var body: some View {
        NavigationStack {
            Form {
                if AIAssistant.isAvailable {
                    Section {
                        HStack {
                            TextField("z. B. 45 € Tanken bei Aral gestern", text: $sentence)
                                .onSubmit(fill)
                            if isFilling {
                                ProgressView()
                            } else {
                                Button("Ausfüllen", systemImage: "apple.intelligence", action: fill)
                                    .labelStyle(.iconOnly)
                                    .disabled(sentence.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                    } footer: {
                        Text(fillHint ?? "Beschreibe den Umsatz in einem Satz – Apple Intelligence füllt die Felder auf dem Gerät aus. Prüfe sie vor dem Sichern.")
                    }
                }
                Section {
                    Picker("Art", selection: $direction) {
                        ForEach(Direction.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    TextField("Betrag", text: $amountText, prompt: Text("0,00"))
                        .font(.largeTitle.weight(.semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .focused($amountFocused)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .accessibilityLabel("Betrag in \(account?.currencyCode ?? "EUR")")
                }

                Section {
                    TextField(direction == .expense ? "Empfänger" : "Von", text: $payee)
                        .textContentType(.organizationName)
                    DatePicker("Datum", selection: $date, displayedComponents: .date)
                    if model.accounts.count > 1 {
                        Picker("Konto", selection: Binding(get: { account?.id }, set: { accountID = $0 })) {
                            ForEach(model.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    }
                    Picker("Kategorie", selection: $categoryID) {
                        Text("Automatisch").tag(UUID?.none)
                        ForEach(model.categories) { category in
                            Label(category.displayName, systemImage: category.symbol).tag(UUID?.some(category.id))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Neuer Umsatz")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern", action: save)
                        .disabled(amount == nil)
                }
            }
            .onAppear { amountFocused = true }
        }
        .presentationDetents([.medium, .large])
    }

    /// Fills the form from a sentence; the person reviews and saves (HIG generative-ai.md: keep people in control).
    private func fill() {
        let text = sentence.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        isFilling = true
        Task {
            defer { isFilling = false }
            do {
                let draft = try await AIAssistant.draft(from: text)
                guard draft.amount > 0, draft.amount < 1_000_000 else {
                    fillHint = "Kein Betrag erkannt. Trage ihn bitte selbst ein."
                    return
                }
                amountText = draft.amount.formatted(.number.precision(.fractionLength(0...2)))
                direction = draft.isIncome ? .income : .expense
                if let payee = draft.payee, !payee.isEmpty { self.payee = payee }
                if let name = draft.category, let match = model.categories.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    categoryID = match.id
                }
                date = Calendar.current.date(byAdding: .day, value: -max(0, min(draft.daysAgo, 60)), to: Date()) ?? Date()
                fillHint = "Ausgefüllt – bitte prüfen."
            } catch {
                fillHint = "Das hat nicht geklappt. Fülle die Felder bitte selbst aus."
            }
        }
    }

    private func save() {
        guard let amount, let account else { return }
        let record = TransactionRecord(
            accountID: account.id,
            bookingDate: BankDate(date: date),
            amount: amount,
            counterpartyName: payee.trimmingCharacters(in: .whitespaces).isEmpty ? nil : payee,
            categoryID: categoryID
        )
        model.addTransaction(record)
        dismiss()
    }
}

/// Parses what people type into the amount field ("12,50", "12.50", "1.234,5").
enum AmountInput {
    static func parse(_ text: String) -> Decimal? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        let decimalSeparator = Locale.current.decimalSeparator ?? ","
        var normalized = cleaned
        if decimalSeparator == "," {
            normalized = normalized.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else {
            normalized = normalized.replacingOccurrences(of: ",", with: "")
        }
        guard normalized.allSatisfy({ $0.isNumber || $0 == "." }), normalized.filter({ $0 == "." }).count <= 1 else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// Create or edit an account.
struct AccountEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var account: Account
    @State private var openingText = ""
    @State private var confirmsDelete = false

    private var isNew: Bool { !model.accounts.contains { $0.id == account.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $account.name, prompt: Text("z. B. Girokonto"))
                    Picker("Art", selection: $account.kind) {
                        ForEach(Account.Kind.allCases, id: \.self) { kind in
                            Label(kind.title, systemImage: kind.symbol).tag(kind)
                        }
                    }
                    TextField("Bank", text: Binding(get: { account.bankName ?? "" }, set: { account.bankName = $0.isEmpty ? nil : $0 }))
                    TextField("IBAN", text: Binding(get: { account.iban ?? "" }, set: { account.iban = $0.isEmpty ? nil : IBAN.normalize($0) }))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                }
                Section {
                    TextField("Anfangssaldo", text: $openingText, prompt: Text("0,00"))
                        .monospacedDigit()
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                } footer: {
                    Text("Kontostand vor dem ersten erfassten Umsatz. Negativ mit Minus, z. B. -120,00.")
                }
                if let iban = account.iban, !iban.isEmpty, !IBAN.isValid(iban) {
                    Section {
                        Label("Die IBAN scheint nicht korrekt zu sein. Prüfe die Eingabe.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                if !isNew {
                    Section {
                        Button("Konto löschen", role: .destructive) { confirmsDelete = true }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Neues Konto" : "Konto")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern", action: save)
                        .disabled(account.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Konto „\(account.name)“ löschen?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Konto und alle Umsätze löschen", role: .destructive) {
                    model.deleteAccount(account.id)
                    dismiss()
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Alle Umsätze dieses Kontos werden auf allen deinen Geräten gelöscht.")
            }
            .onAppear {
                if account.openingBalanceMinor != 0 {
                    openingText = Money(minorUnits: account.openingBalanceMinor, currency: account.currency).amount.formatted(.number.precision(.fractionLength(2)))
                }
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        var negative = false
        var text = openingText
        if text.hasPrefix("-") || text.hasPrefix("−") { negative = true; text.removeFirst() }
        if let value = AmountInput.parse(text), let money = try? Money(negative ? -value : value, currency: account.currency) {
            account.openingBalanceMinor = money.minorUnits
        } else if text.isEmpty {
            account.openingBalanceMinor = 0
        }
        model.save(account)
        dismiss()
    }
}
