// SPDX-License-Identifier: MPL-2.0

import Importing
import Money
import PhotosUI
import Receipts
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
        case items = "Positionen"
        var id: Self { self }
    }

    /// One editable receipt position.
    struct ItemDraft: Identifiable, Hashable {
        let id = UUID()
        var name: String
        var amountText: String
        var members: Set<UUID>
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
    /// The rate follows the ECB reference rate until the user types their own.
    @State private var rateIsAutomatic = true
    @State private var rateDay: String?
    @State private var categoryKey: String?
    @State private var items: [ItemDraft] = []
    @State private var photoItem: PhotosPickerItem?
    @State private var isScanning = false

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
        case .items:
            guard let amount else { return nil }
            let lineItems = items.compactMap { draft -> LineItem? in
                guard let value = AmountInput.parse(draft.amountText), let money = try? Money(value, currency: amount.currency) else { return nil }
                return LineItem(name: draft.name, amount: money, members: detail.people.map(\.id).filter(draft.members.contains))
            }
            return lineItems.isEmpty ? nil : try? ItemSplit.rule(items: lineItems, total: amount)
        case .equal:
            let ids = detail.people.map(\.id).filter(included.contains)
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
        if mode == .items, items.contains(where: { $0.members.isEmpty }) { return "Jede Position braucht mindestens eine Person." }
        guard let rule else { return mode == .items ? "Füge Positionen hinzu oder scanne den Beleg." : "Wähle aus, wer an der Ausgabe beteiligt ist." }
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
                            ForEach(model.exchangeRates.currencyCodes.filter { $0 != currency.code }, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Kurs: 1 \(originalCode) = … \(currency.code)", text: Binding(
                            get: { rateText },
                            set: { rateText = $0; rateIsAutomatic = false }
                        ))
                        .monospacedDigit()
                        RateSourceNote(isAutomatic: rateIsAutomatic, day: rateDay) {
                            rateIsAutomatic = true
                            applyAutomaticRate()
                        }
                        if let amount { LabeledContent("In \(currency.code)") { MoneyText(money: amount, showsSign: false, colorsIncome: false) } }
                    }
                    DatePicker("Datum", selection: $date, displayedComponents: .date)
                    Picker("Bezahlt von", selection: $payerID) {
                        ForEach(detail.members) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Picker("Kategorie", selection: $categoryKey) {
                        Text("Keine").tag(String?.none)
                        ForEach(GroupCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag(String?.some($0.rawValue)) }
                    }
                }

                Section {
                    Picker("Aufteilung", selection: $mode) {
                        ForEach(Mode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if mode == .items {
                        itemRows
                    } else {
                        ForEach(detail.people) { member in
                            splitRow(member)
                        }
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
            .task(id: foreignCurrency) {
                guard foreignCurrency else { return }
                UserDefaults.standard.set(true, forKey: "usesForeignCurrency")
                applyAutomaticRate()
                await model.exchangeRates.refreshIfNeeded()
                applyAutomaticRate()
            }
            .onChange(of: originalCode) { applyAutomaticRate() }
            .onChange(of: date) { applyAutomaticRate() }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await scan(item) }
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private var itemRows: some View {
        ForEach($items) { $item in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Position", text: $item.name)
                    TextField("0,00", text: $item.amountText)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(maxWidth: 90)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(detail.people) { member in
                            let isOn = item.members.contains(member.id)
                            Button {
                                if isOn { item.members.remove(member.id) } else { item.members.insert(member.id) }
                            } label: {
                                Label(member.name, systemImage: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(.footnote)
                            }
                            .buttonStyle(.bordered)
                            .tint(isOn ? .accentColor : .secondary)
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .onDelete { items.remove(atOffsets: $0) }
        Button("Position hinzufügen", systemImage: "plus") {
            items.append(ItemDraft(name: "", amountText: "", members: []))
        }
        PhotosPicker(selection: $photoItem, matching: .images) {
            if isScanning { ProgressView() } else { Label("Beleg scannen", systemImage: "doc.text.viewfinder") }
        }
        .disabled(isScanning)
        if let amount, !items.isEmpty {
            let sum = items.compactMap { AmountInput.parse($0.amountText) }.reduce(Decimal(0), +)
            if sum != amount.amount {
                Text("Positionen ergeben \((try? Money(sum, currency: amount.currency))?.formatted() ?? "–"). Die Differenz (z. B. Trinkgeld) wird anteilig verteilt.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func applyAutomaticRate() {
        guard foreignCurrency, rateIsAutomatic, let source = Currency(code: originalCode) else { return }
        if let found = model.exchangeRates.rate(from: source, to: currency, on: date) {
            rateText = found.rate.formatted(.number.precision(.fractionLength(2...6)))
            rateDay = found.day
        } else {
            rateDay = nil
        }
    }

    /// Reads the positions of a photographed receipt (on-device text recognition).
    private func scan(_ item: PhotosPickerItem) async {
        isScanning = true
        defer { isScanning = false; photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let text = await ReceiptService.recognizeText(data, contentType: .image)
        else {
            model.show("Der Beleg konnte nicht gelesen werden.", isError: true)
            return
        }
        let found = ReceiptParser.items(text, currency: foreignCurrency ? (Currency(code: originalCode) ?? currency) : currency)
        guard !found.isEmpty else {
            model.show("Auf dem Beleg wurden keine Positionen erkannt.", isError: true)
            return
        }
        items = found.map { ItemDraft(name: $0.name, amountText: $0.amount.amount.formatted(.number.precision(.fractionLength(2))), members: []) }
        if amountText.isEmpty, let total = ReceiptParser.parse(text).total {
            amountText = total.amount.formatted(.number.precision(.fractionLength(2)))
        }
        if title.isEmpty, let merchant = ReceiptParser.parse(text).merchant { title = merchant }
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
        case .items:
            EmptyView()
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
        included = Set(detail.people.map(\.id))
        shares = Dictionary(uniqueKeysWithValues: detail.people.map { ($0.id, 1) })
        payerID = detail.local?.myMemberID ?? detail.people.first?.id
        guard let expense else { return }
        title = expense.title
        categoryKey = expense.categoryKey
        date = BankDate(isoString: expense.date)?.date ?? Date()
        payerID = expense.payerID
        if let originalMinor = expense.originalAmountMinor, let code = expense.originalCurrencyCode, let source = Currency(code: code) {
            foreignCurrency = true
            originalCode = code
            rateText = expense.exchangeRate ?? ""
            rateIsAutomatic = false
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
        record.categoryKey = categoryKey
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

/// Categories for group expenses (stored as stable keys).
enum GroupCategory: String, CaseIterable, Identifiable {
    case food, groceries, lodging, transport, activities, shopping, other
    var id: Self { self }

    var title: String {
        switch self {
        case .food: String(localized: "Essen & Trinken")
        case .groceries: String(localized: "Einkauf")
        case .lodging: String(localized: "Unterkunft")
        case .transport: String(localized: "Unterwegs")
        case .activities: String(localized: "Unternehmungen")
        case .shopping: String(localized: "Shopping")
        case .other: String(localized: "Sonstiges")
        }
    }

    var symbol: String {
        switch self {
        case .food: "fork.knife"
        case .groceries: "cart"
        case .lodging: "bed.double"
        case .transport: "car"
        case .activities: "ticket"
        case .shopping: "bag"
        case .other: "square.grid.2x2"
        }
    }
}
