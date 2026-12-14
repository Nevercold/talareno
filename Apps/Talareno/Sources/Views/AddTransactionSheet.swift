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
        case transfer = "Umbuchung"
        var id: Self { self }
    }

    @State private var amountText = ""
    @State private var direction: Direction = .expense
    @State private var payee = ""
    @State private var date = Date()
    @State private var accountID: UUID?
    @State private var categoryID: UUID?
    @State private var targetAccountID: UUID?
    @FocusState private var amountFocused: Bool
    @State private var sentence = ""
    @State private var isFilling = false
    @State private var fillHint: String?
    /// Remembered across entries, e.g. for a whole trip abroad.
    @AppStorage("entryInForeignCurrency") private var foreignCurrency = false
    @AppStorage("entryCurrency") private var originalCode = "USD"
    @State private var rateText = ""
    @State private var rateIsAutomatic = true
    @State private var rateDay: String?

    private var account: Account? {
        model.accounts.first { $0.id == accountID } ?? model.accounts.first
    }

    private var isForeign: Bool { foreignCurrency && direction != .transfer && originalCode != account?.currencyCode }

    /// The amount as typed, in the account currency or in the foreign currency.
    private var original: Money? {
        guard let account, let value = AmountInput.parse(amountText), value > 0 else { return nil }
        let currency = isForeign ? (Currency(code: originalCode) ?? account.currency) : account.currency
        return try? Money(direction == .expense ? -value : value, currency: currency)
    }

    /// What is booked: in the account currency, converted with the rate if needed.
    private var amount: Money? {
        guard let original, let account else { return nil }
        guard isForeign else { return original }
        guard let rate = AmountInput.parse(rateText), rate > 0,
              let exchange = try? ExchangeRate(source: original.currency, target: account.currency, rate: rate, date: date)
        else { return nil }
        return try? exchange.convert(original)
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
                        Text(fillHint ?? String(localized: "Beschreibe den Umsatz in einem Satz – Apple Intelligence füllt die Felder auf dem Gerät aus. Prüfe sie vor dem Sichern."))
                    }
                }
                Section {
                    Picker("Art", selection: $direction) {
                        ForEach(Direction.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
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
                        .accessibilityLabel("Betrag in \(isForeign ? originalCode : (account?.currencyCode ?? "EUR"))")
                    if direction != .transfer {
                        Toggle("Andere Währung", isOn: $foreignCurrency)
                    }
                    if foreignCurrency, direction != .transfer, let account {
                        Picker("Währung", selection: $originalCode) {
                            ForEach(model.exchangeRates.currencyCodes.filter { $0 != account.currencyCode }, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Kurs: 1 \(originalCode) = … \(account.currencyCode)", text: Binding(
                            get: { rateText },
                            set: { rateText = $0; rateIsAutomatic = false }
                        ))
                        .monospacedDigit()
                        if let amount {
                            LabeledContent("In \(account.currencyCode)") { MoneyText(money: amount, showsSign: false, colorsIncome: false) }
                        }
                        RateSourceNote(isAutomatic: rateIsAutomatic, day: rateDay) {
                            rateIsAutomatic = true
                            applyAutomaticRate()
                        }
                    }
                }

                if direction == .transfer {
                    Section {
                        Picker("Von", selection: Binding(get: { account?.id }, set: { accountID = $0 })) {
                            ForEach(model.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        Picker("Nach", selection: $targetAccountID) {
                            Text("Bitte wählen").tag(UUID?.none)
                            ForEach(model.accounts.filter { $0.id != account?.id && $0.currencyCode == account?.currencyCode }) {
                                Text($0.name).tag(UUID?.some($0.id))
                            }
                        }
                        DatePicker("Datum", selection: $date, displayedComponents: .date)
                    } footer: {
                        Text("Geld zwischen deinen eigenen Konten, z. B. Abhebung aufs Bargeldkonto. Zählt weder als Ausgabe noch als Einnahme.")
                    }
                } else {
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
                        .disabled(direction == .transfer ? (targetAccountID == nil || AmountInput.parse(amountText) == nil) : amount == nil)
                }
            }
            .onAppear { amountFocused = true }
            .task(id: foreignCurrency) {
                guard foreignCurrency else { return }
                UserDefaults.standard.set(true, forKey: "usesForeignCurrency")
                applyAutomaticRate()
                await model.exchangeRates.refreshIfNeeded()
                applyAutomaticRate()
            }
            .onChange(of: originalCode) { applyAutomaticRate() }
            .onChange(of: date) { applyAutomaticRate() }
            .onChange(of: accountID) { applyAutomaticRate() }
        }
        .presentationDetents([.medium, .large])
    }

    private func applyAutomaticRate() {
        guard foreignCurrency, rateIsAutomatic, let account, let source = Currency(code: originalCode) else { return }
        if let found = model.exchangeRates.rate(from: source, to: account.currency, on: date) {
            rateText = found.rate.formatted(.number.precision(.fractionLength(2...6)))
            rateDay = found.day
        } else {
            rateDay = nil
        }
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
                    fillHint = String(localized: "Kein Betrag erkannt. Trage ihn bitte selbst ein.")
                    return
                }
                amountText = draft.amount.formatted(.number.precision(.fractionLength(0...2)))
                direction = draft.isIncome ? .income : .expense
                if let payee = draft.payee, !payee.isEmpty { self.payee = payee }
                if let name = draft.category, let match = model.categories.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    categoryID = match.id
                }
                date = Calendar.current.date(byAdding: .day, value: -max(0, min(draft.daysAgo, 60)), to: Date()) ?? Date()
                fillHint = String(localized: "Ausgefüllt – bitte prüfen.")
            } catch {
                fillHint = String(localized: "Das hat nicht geklappt. Fülle die Felder bitte selbst aus.")
            }
        }
    }

    /// Keeps the original amount and the rate with the booking.
    private var originalNote: String? {
        guard let original, isForeign else { return nil }
        let absolute = (try? original.isNegative ? original.negated() : original) ?? original
        return String(localized: "Originalbetrag \(absolute.formatted()) · Kurs \(rateText)")
    }

    private func save() {
        if direction == .transfer {
            guard let account, let targetAccountID, let value = AmountInput.parse(amountText), value > 0,
                  let money = try? Money(value, currency: account.currency)
            else { return }
            if model.bookTransfer(money, from: account.id, to: targetAccountID, date: BankDate(date: date)) { dismiss() }
            return
        }
        guard let amount, let account else { return }
        let record = TransactionRecord(
            accountID: account.id,
            bookingDate: BankDate(date: date),
            amount: amount,
            counterpartyName: payee.trimmingCharacters(in: .whitespaces).isEmpty ? nil : payee,
            categoryID: categoryID,
            note: isForeign ? originalNote : nil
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
                    if account.bankIdentificationHash != nil {
                        Text("Wird bei jedem Abruf so gesetzt, dass der Kontostand dem Saldo der Bank entspricht.")
                    } else {
                        Text("Kontostand vor dem ersten erfassten Umsatz. Negativ mit Minus, z. B. -120,00.")
                    }
                }
                Section {
                    Toggle("In Gesamtsumme einbeziehen", isOn: $account.includeInTotal)
                } footer: {
                    Text("Ausgeschaltet zählt das Konto weder im Kontostand oben noch in Vermögen und Monatsprognose – etwa für ein Gemeinschafts- oder Geschäftskonto. Seine Umsätze bleiben sichtbar.")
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
