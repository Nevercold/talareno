// SPDX-License-Identifier: MPL-2.0

import Sync
import SwiftUI

/// Top-level navigation: a tab bar that becomes a sidebar on iPad and Mac.
/// Tabs only navigate; actions live in toolbars (HIG tab-bars.md › Best practices).
struct RootView: View {
    enum Section: Hashable {
        case overview, transactions, groups, contracts, spending, search
    }

    @Environment(AppModel.self) private var model
    @State private var selection: Section = .overview

    var body: some View {
        @Bindable var model = model
        TabView(selection: $selection) {
            Tab("Übersicht", systemImage: "house", value: Section.overview) {
                NavigationStack { OverviewView() }
            }
            Tab("Umsätze", systemImage: "list.bullet.rectangle", value: Section.transactions) {
                NavigationStack { TransactionsView() }
            }
            Tab("Gruppen", systemImage: "person.3", value: Section.groups) {
                NavigationStack { GroupsView() }
            }
            Tab("Verträge", systemImage: "repeat", value: Section.contracts) {
                NavigationStack { ContractsView() }
            }
            Tab("Budgets", systemImage: "chart.bar", value: Section.spending) {
                NavigationStack { SpendingView() }
            }
            Tab(value: Section.search, role: .search) {
                NavigationStack { SearchView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .sheet(isPresented: $model.isPresentingAddTransaction) {
            AddTransactionSheet()
        }
        .modifier(StatementImporterModifier())
        .onOpenURL { url in
            if model.bank.handle(openURL: url) { return }
            if GroupInvitation(url: url) != nil {
                selection = .groups
                Task { _ = await model.cloud.acceptInvitation(url) }
            }
        }
        .confirmationDialog(
            model.pendingAccountChange == .signedOut ? "Von iCloud abgemeldet" : "Anderer iCloud-Account",
            isPresented: Binding(get: { model.pendingAccountChange != nil }, set: { if !$0 { model.pendingAccountChange = nil } }),
            titleVisibility: .visible
        ) {
            Button("Daten auf diesem Gerät behalten") { model.pendingAccountChange = nil }
            Button("Daten von diesem Gerät entfernen", role: .destructive) { model.eraseLocalData() }
        } message: {
            Text("Die Daten in iCloud bleiben erhalten. Möchtest du die lokale Kopie auf diesem Gerät behalten?")
        }
    }
}

/// File import for CSV/CAMT statements, shared by toolbar buttons and the ⌘I menu command.
struct StatementImporterModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var pickedURL: URL?

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .fileImporter(isPresented: $model.isPresentingImport, allowedContentTypes: [.commaSeparatedText, .plainText, .xml, .data]) { result in
                switch result {
                case let .success(url):
                    if model.accounts.count == 1, let account = model.accounts.first {
                        model.importStatement(from: url, into: account.id)
                    } else if model.accounts.isEmpty {
                        model.show("Lege zuerst ein Konto an, in das die Umsätze importiert werden.", isError: true)
                    } else {
                        pickedURL = url
                    }
                case let .failure(error):
                    model.show("Datei konnte nicht geöffnet werden: \(error.localizedDescription)", isError: true)
                }
            }
            .confirmationDialog("In welches Konto importieren?", isPresented: Binding(get: { pickedURL != nil }, set: { if !$0 { pickedURL = nil } }), titleVisibility: .visible) {
                ForEach(model.accounts) { account in
                    Button(account.name) {
                        if let url = pickedURL { model.importStatement(from: url, into: account.id) }
                        pickedURL = nil
                    }
                }
                Button("Abbrechen", role: .cancel) { pickedURL = nil }
            }
    }
}
