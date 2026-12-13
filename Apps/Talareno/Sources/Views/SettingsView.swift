// SPDX-License-Identifier: MPL-2.0

import SwiftUI

/// Infrequently changed options only (HIG settings.md). Discreet mode lives in the overview toolbar.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @AppStorage("iCloudSyncEnabled") private var iCloudSync = true

    var body: some View {
        @Bindable var lock = lock
        Form {
            Section {
                Toggle("Mit iCloud synchronisieren", isOn: $iCloudSync)
                    .onChange(of: iCloudSync) { _, enabled in
                        if enabled { model.cloud.startIfEnabled() } else { model.cloud.stop() }
                    }
                NavigationLink("Was Apple über dich sieht") { PrivacyReportView() }
            } header: {
                Text("Synchronisation")
            } footer: {
                Text("Deine Daten werden auf dem Gerät verschlüsselt, bevor sie in iCloud gespeichert werden. Weder Apple noch wltr.digital können sie lesen.")
            }

            Section {
                Toggle("App-Sperre", isOn: Binding(get: { lock.isEnabled }, set: { lock.isEnabled = $0 }))
            } header: {
                Text("Sicherheit")
            } footer: {
                Text("Fragt beim Öffnen nach Face ID, Touch ID oder dem Gerätecode.")
            }

            Section {
                NavigationLink {
                    EnableBankingSetupView()
                } label: {
                    Label("Bankverbindung (Enable Banking)", systemImage: "building.columns")
                }
            } header: {
                Text("Bankanbindung")
            } footer: {
                Text("Optional. Ohne Bankverbindung importierst du Kontoauszüge als CSV oder CAMT.")
            }

            Section("Daten") {
                NavigationLink {
                    DataExportView()
                } label: {
                    Label("Backup & Export", systemImage: "externaldrive")
                }
                if model.hasDemoData {
                    Button("Beispieldaten entfernen", role: .destructive) { model.removeDemoData() }
                } else {
                    Button("Beispieldaten laden") { model.loadDemoData() }
                }
            }

            Section {
                NavigationLink {
                    TipJarView()
                } label: {
                    Label("Talareno unterstützen", systemImage: "heart")
                }
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                Link("Datenschutzerklärung", destination: URL(string: "https://wltr.digital/de/rechtliches/datenschutz-talareno")!)
                Link("Nutzungsbedingungen", destination: URL(string: "https://wltr.digital/de/rechtliches/nutzungsbedingungen-talareno")!)
                Link("Quellcode (MPL-2.0)", destination: URL(string: "https://github.com/Nevercold/talareno")!)
            } header: {
                Text("Über Talareno")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Einstellungen")
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
        }
        #endif
    }
}
