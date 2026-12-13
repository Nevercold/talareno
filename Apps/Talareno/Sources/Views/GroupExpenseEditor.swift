// SPDX-License-Identifier: MPL-2.0

import Importing
import Money
import Splitting
import Storage
import SwiftUI

/// Add or edit a group expense: amount, who paid, how it is split. Sheet with Cancel/Save (HIG sheets.md).
struct GroupExpenseEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let detail: GroupStore.Detail
    let expense: GroupExpense?

    enum Mode: String, CaseIterable, Identifiable {
        case equal = "Gleich"
        case shares = "Anteile"
        case exact = "Beträge"
        var id: Self { self }
    }

    @State private var title = ""
    @State private var amountText = ""
    @State private var date = Date()
    @State private var payerID: UUID?
    @State private var mode: Mode = .equal
    @State private var included: Set<UUID> = []
    @State private var shares: [UUID: Int64] = [:]
    @State private var exactTexts: [UUID: String] = [:]
    @State private var foreignCurrency = false
    @State private var originalCode = "USD"
    @State private var rateText = ""

    private var currency: Currency { detail.group.currency }

    /// Amount in the group currency (converted when a foreign currency is used).
    private var amount: Money? {
        guard let value = AmountInput.parse(amountText), value > 0 else { return nil }
        if foreignCurrency {
            guard let source = Currency(code: originalCode), let rate = AmountInput.parse(rateText), rate > 0,
                  let original = try? Money(value, currency: source),
                  let exchange = try? ExchangeRate(source: source, target: currency, rate: rate, date: date)
            else { return nil }
            return try? exchange.convert(original)
        }
        return try? Money(value, currency: currency)
    }

    private var rule: SplitRule? {
        switch mode {
        case .equal:
            let ids = detail.members.map(\.id).filter(included.contains)
            return ids.isEmpty ? nil : .equal(ids)
        case .shares:
            let weights = shares.filter { $0.value > 0 }
            return weights.isEmpty ? nil : .shares(weights)
        case .exact:
            var map: [UUID: Int64] = [:]
            for (id, text) in exactTexts {
                guard let value = AmountInput.parse(text), let money = try? Money(value, currency: currency), money.minorUnits > 0 else { continue }
                map[id] = money.minorUnits
            }
            return map.isEmpty ? nil : .exact(map)
        }
    }

    private var validationMessage: String? {
        guard let amount else { return nil }
        guard let rule else { return "Wähle aus, wer an der Ausgabe beteiligt ist." }
        do {
            _ = try rule.parts(of: amount)
            return nil
        } catch SplitError.amountsDoNotAddUp(_, let got) {
            let difference = (try? amount.subtracting(got)) ?? amount
            return "Die Beträge ergeben \(got.formatted()) – es fehlen noch \(difference.formatted())."
        } catch {
            return "Diese Aufteilung geht nicht auf."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Wofür?", text: $title, prompt: Text("z. B. Abendessen"))
                    TextField("Betrag", text: $amountText, prompt: Text("0,00"))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    Toggle("Andere Währung", isOn: $foreignCurrency)
                    if foreignCurrency {
                        Picker("Bezahlt in", selection: $originalCode) {
                            ForEach(["USD", "GBP", "CHF", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "TRY", "JPY", "EUR"].filter { $0 != currency.code }, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Kurs: 1 \(originalCode) = … \(currency.code)", text: $rateText)
                            .monospacedDigit()
                        if let amount { LabeledContent("In \(currency.code)") { MoneyText(money: amount, showsSign: false, colorsIncome: false) } }
                    }
                    DatePicker("Datum", selection: $date, displayedComponents: .date)
                    Picker("Bezahlt von", selection: $payerID) {
                        ForEach(detail.members) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }

                Section {
                    Picker("Aufteilung", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(detail.members) { member in
                        splitRow(member)
                    }
                } header: {
                    Text("Für wen")
                } footer: {
                    if let validationMessage { Text(validationMessage).foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(expense == nil ? "Neue Ausgabe" : "Ausgabe")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern", action: save)
                        .disabled(amount == nil || rule == nil || validationMessage != nil || payerID == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private func splitRow(_ member: GroupMember) -> some View {
        switch mode {
        case .equal:
            Toggle(member.name, isOn: Binding(
                get: { included.contains(member.id) },
                set: { if $0 { included.insert(member.id) } else { included.remove(member.id) } }
            ))
        case .shares:
            Stepper(value: Binding(get: { shares[member.id, default: 1] }, set: { shares[member.id] = $0 }), in: 0...20) {
                LabeledContent(member.name, value: "\(shares[member.id, default: 1])×")
            }
        case .exact:
            LabeledContent(member.name) {
                TextField("0,00", text: Binding(get: { exactTexts[member.id, default: ""] }, set: { exactTexts[member.id] = $0 }))
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            }
        }
    }

    private func load() {
        included = Set(detail.members.map(\.id))
        shares = Dictionary(uniqueKeysWithValues: detail.members.map { ($0.id, 1) })
        payerID = detail.local?.myMemberID ?? detail.members.first?.id
        guard let expense else { return }
        title = expense.title
        date = BankDate(isoString: expense.date)?.date ?? Date()
        payerID = expense.payerID
        if let originalMinor = expense.originalAmountMinor, let code = expense.originalCurrencyCode, let source = Currency(code: code) {
            foreignCurrency = true
            originalCode = code
            rateText = expense.exchangeRate ?? ""
            amountText = Money(minorUnits: originalMinor, currency: source).amount.formatted(.number.precision(.fractionLength(0...2)))
        } else {
            amountText = expense.amount.amount.formatted(.number.precision(.fractionLength(0...2)))
        }
        switch GroupStore.decodeRule(expense.splitJSON) {
        case let .equal(ids)?: mode = .equal; included = Set(ids)
        case let .shares(map)?: mode = .shares; shares = map
        case let .exact(map)?:
            mode = .exact
            exactTexts = map.mapValues { Money(minorUnits: $0, currency: currency).amount.formatted(.number.precision(.fractionLength(2))) }
        case .percent?, nil: break
        }
    }

    private func save() {
        guard let amount, let rule, let payerID else { return }
        var record = expense ?? GroupExpense(
            groupID: detail.group.id, title: "", amount: amount, date: "", payerID: payerID, splitJSON: "", createdByID: detail.local?.myMemberID
        )
        record.title = title.trimmingCharacters(in: .whitespaces)
        record.amountMinor = amount.minorUnits
        record.currencyCode = amount.currency.code
        record.date = BankDate(date: date).description
        record.payerID = payerID
        record.splitJSON = GroupStore.encodeRule(rule)
        if foreignCurrency, let value = AmountInput.parse(amountText), let source = Currency(code: originalCode), let original = try? Money(value, currency: source) {
            record.originalAmountMinor = original.minorUnits
            record.originalCurrencyCode = source.code
            record.exchangeRate = rateText
        } else {
            record.originalAmountMinor = nil
            record.originalCurrencyCode = nil
            record.exchangeRate = nil
        }
        model.groupStore.save(record)
        dismiss()
    }
}
