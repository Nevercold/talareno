// SPDX-License-Identifier: MPL-2.0

import Importing
import Money
import Storage
import SwiftUI

/// Savings goals ("Spartöpfe") with progress shown as bar and text.
struct SavingsGoalsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("discreetMode") private var discreet = false
    @State private var editing: SavingsGoal?
    @State private var depositing: SavingsGoal?

    var body: some View {
        Section {
            ForEach(model.savingsGoals) { goal in
                Button { editing = goal } label: { row(goal) }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading) {
                        Button("Zurücklegen", systemImage: "plus.circle") { depositing = goal }
                            .tint(.accentColor)
                    }
                    .swipeActions {
                        Button("Löschen", systemImage: "trash", role: .destructive) { model.deleteSavingsGoal(goal.id) }
                    }
                    .contextMenu {
                        Button("Betrag zurücklegen", systemImage: "plus.circle") { depositing = goal }
                        Button("Bearbeiten", systemImage: "pencil") { editing = goal }
                    }
            }
            Button {
                editing = SavingsGoal(name: "", target: Money(minorUnits: 0, currency: model.primaryCurrency))
            } label: {
                Label("Neuer Spartopf", systemImage: "plus")
            }
        } header: {
            Text("Spartöpfe")
        } footer: {
            if model.savingsGoals.isEmpty {
                Text("Zum Beispiel für den nächsten Urlaub oder ein neues Fahrrad. Talareno zeigt dir, wie viel du monatlich zurücklegen solltest.")
            }
        }
        .sheet(item: $editing) { goal in SavingsGoalEditor(goal: goal) }
        .sheet(item: $depositing) { goal in DepositSheet(goal: goal) }
    }

    private func row(_ goal: SavingsGoal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(goal.name, systemImage: goal.symbol)
                Spacer()
                if goal.progress >= 1 {
                    Label("erreicht", systemImage: "checkmark.seal.fill").font(.footnote.weight(.medium)).foregroundStyle(.green)
                }
            }
            ProgressView(value: goal.progress)
            HStack {
                Text(discreet ? "•••" : "\(goal.saved.formatted()) von \(goal.target.formatted())")
                Spacer()
                if let rate = goal.monthlyRate(today: model.today), !discreet {
                    Text("\(rate.formatted()) pro Monat")
                }
            }
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct SavingsGoalEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var goal: SavingsGoal
    @State private var targetText = ""
    @State private var hasDeadline = false
    @State private var deadline = Calendar.current.date(byAdding: .month, value: 6, to: Date()) ?? Date()

    private let symbols = ["banknote", "airplane", "car", "bicycle", "house", "gift", "laptopcomputer", "graduationcap", "heart"]
    private var isNew: Bool { !model.savingsGoals.contains { $0.id == goal.id } }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $goal.name, prompt: Text("z. B. Urlaub 2027"))
                TextField("Ziel", text: $targetText, prompt: Text("z. B. 1500"))
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                Picker("Symbol", selection: $goal.symbol) {
                    ForEach(symbols, id: \.self) { Image(systemName: $0).tag($0) }
                }
                Toggle("Bis zu einem Datum", isOn: $hasDeadline)
                if hasDeadline {
                    DatePicker("Datum", selection: $deadline, in: Date()..., displayedComponents: .date)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Neuer Spartopf" : goal.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern", action: save)
                        .disabled(goal.name.trimmingCharacters(in: .whitespaces).isEmpty || AmountInput.parse(targetText) == nil)
                }
            }
            .onAppear {
                if goal.targetMinor > 0 { targetText = goal.target.amount.formatted(.number.precision(.fractionLength(0...2))) }
                if let text = goal.deadline, let date = BankDate(isoString: text)?.date { hasDeadline = true; deadline = date }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let value = AmountInput.parse(targetText), let target = try? Money(value, currency: goal.currency) else { return }
        goal.targetMinor = target.minorUnits
        goal.deadline = hasDeadline ? BankDate(date: deadline).description : nil
        model.save(goal)
        dismiss()
    }
}

struct DepositSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let goal: SavingsGoal
    @State private var amountText = ""
    @State private var withdraw = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Art", selection: $withdraw) {
                    Text("Zurücklegen").tag(false)
                    Text("Entnehmen").tag(true)
                }
                .pickerStyle(.segmented)
                TextField("Betrag", text: $amountText, prompt: Text("0,00"))
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            }
            .formStyle(.grouped)
            .navigationTitle(goal.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        guard let value = AmountInput.parse(amountText), let money = try? Money(value, currency: goal.currency) else { return }
                        var updated = goal
                        updated.savedMinor = max(0, goal.savedMinor + (withdraw ? -money.minorUnits : money.minorUnits))
                        model.save(updated)
                        dismiss()
                    }
                    .disabled(AmountInput.parse(amountText) == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
