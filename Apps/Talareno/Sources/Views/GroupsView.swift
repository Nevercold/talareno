// SPDX-License-Identifier: MPL-2.0

import Money
import Splitting
import Storage
import SwiftUI

/// Groups and trips (the Splitwise part).
struct GroupsView: View {
    @Environment(AppModel.self) private var model
    @State private var showsNewGroup = false

    private var store: GroupStore { model.groupStore }

    var body: some View {
        Group {
            if store.groups.isEmpty && store.pendingJoins.isEmpty {
                ContentUnavailableView {
                    Label("Noch keine Gruppen", systemImage: "person.3")
                } description: {
                    Text("Lege eine Reise, WG oder Gruppe an, lade andere ein und teilt eure Ausgaben. Talareno rechnet aus, wer wem wie viel schuldet.")
                } actions: {
                    Button("Gruppe anlegen") { showsNewGroup = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if !store.pendingJoins.isEmpty {
                        Section {
                            ForEach(store.pendingJoins, id: \.requestID) { join in
                                VStack(alignment: .leading, spacing: 4) {
                                    Label("Warte auf Bestätigung", systemImage: "hourglass")
                                    Text("Dein Code: \(join.safetyCode)")
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } footer: {
                            Text("Der Besitzer der Gruppe muss deinen Beitritt bestätigen. Er sieht denselben Code.")
                        }
                    }
                    ForEach(store.groups) { group in
                        NavigationLink(value: group.id) {
                            GroupRow(group: group)
                        }
                    }
                }
                .navigationDestination(for: UUID.self) { id in
                    GroupDetailView(groupID: id)
                }
            }
        }
        .navigationTitle("Gruppen")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Neue Gruppe", systemImage: "plus") { showsNewGroup = true }
            }
        }
        .sheet(isPresented: $showsNewGroup) { NewGroupSheet() }
        .banner(model)
    }
}

struct GroupRow: View {
    @Environment(AppModel.self) private var model
    let group: GroupRecord

    var body: some View {
        let detail = model.groupStore.detail(group.id)
        HStack(spacing: 12) {
            Image(systemName: group.symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                Text("\(detail?.members.count ?? 0) Personen · \(group.kind.title)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let detail, let me = detail.me, let balance = detail.balances[me.id], !balance.isZero {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(balance.isPositive ? "du bekommst" : "du schuldest")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    MoneyText(money: (try? balance.isNegative ? balance.negated() : balance) ?? balance, showsSign: false, colorsIncome: false)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct NewGroupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("groupDisplayName") private var myName = ""
    @State private var name = ""
    @State private var kind: GroupRecord.Kind = .trip
    @State private var currencyCode = "EUR"

    private let currencies = ["EUR", "CHF", "GBP", "USD", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "TRY", "JPY"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("z. B. Mallorca 2027"))
                    Picker("Art", selection: $kind) {
                        ForEach(GroupRecord.Kind.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Währung", selection: $currencyCode) {
                        ForEach(currencies, id: \.self) { Text($0).tag($0) }
                    }
                }
                Section {
                    TextField("Dein Name in der Gruppe", text: $myName)
                        .textContentType(.givenName)
                } footer: {
                    Text("So sehen dich die anderen. Ausgaben in anderen Währungen rechnest du beim Eintragen in die Gruppenwährung um.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Neue Gruppe")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Anlegen") {
                        guard let currency = Currency(code: currencyCode) else { return }
                        _ = model.groupStore.createGroup(name: name.trimmingCharacters(in: .whitespaces), kind: kind, currency: currency, myName: myName.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || myName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
