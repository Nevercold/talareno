// SPDX-License-Identifier: MPL-2.0

import SwiftUI

@main
struct TalarenoWatchApp: App {
    @State private var store = WatchStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                OverviewPage()
                GroupsPage()
                QuickExpensePage()
            }
            .tabViewStyle(.verticalPage)
            .environment(store)
            .task { store.activate() }
        }
    }
}

struct OverviewPage: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        NavigationStack {
            List {
                if let payload = store.payload {
                    Section {
                        amountRow("Kontostand", payload.balanceText, discreet: payload.discreet)
                        amountRow("Monatsende", payload.projectedText, discreet: payload.discreet)
                    }
                    if !payload.upcoming.isEmpty {
                        Section("Demnächst") {
                            ForEach(payload.upcoming, id: \.self) { payment in
                                VStack(alignment: .leading) {
                                    Text(payment.name).lineLimit(1)
                                    HStack {
                                        Text(payment.dateText).foregroundStyle(.secondary)
                                        Spacer()
                                        Text(payload.discreet ? "•••" : payment.amountText).monospacedDigit()
                                    }
                                    .font(.footnote)
                                }
                            }
                        }
                    }
                    Text("Stand \(payload.updatedAt.formatted(.relative(presentation: .named)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Öffne Talareno auf deinem iPhone, um die Uhr zu verbinden.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Talareno")
        }
    }

    private func amountRow(_ title: String, _ value: String?, discreet: Bool) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(discreet ? "•••" : (value ?? "–")).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

struct GroupsPage: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        NavigationStack {
            List {
                let groups = store.payload?.groups ?? []
                if groups.isEmpty {
                    Text("Keine Gruppen").foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.self) { group in
                    HStack {
                        Image(systemName: group.symbol).foregroundStyle(.tint).accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(group.name).lineLimit(1)
                            Text(group.label).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(store.payload?.discreet == true && !group.amountText.isEmpty ? "•••" : group.amountText).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .navigationTitle("Gruppen")
        }
    }
}

struct QuickExpensePage: View {
    @Environment(WatchStore.self) private var store
    @State private var amountText = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Betrag", text: $amountText)
                TextField("Wofür?", text: $note)
                Button("Ausgabe buchen") {
                    store.send(WatchExpense(amountText: amountText, note: note))
                    amountText = ""
                    note = ""
                }
                .disabled(amountText.isEmpty || store.isSending)
                if let status = store.status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Erfassen")
        }
    }
}
