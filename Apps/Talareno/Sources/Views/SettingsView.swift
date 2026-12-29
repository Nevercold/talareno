// SPDX-License-Identifier: MPL-2.0

import SwiftUI

/// Infrequently changed options only (HIG settings.md). Discreet mode lives in the overview toolbar.
/// macOS: the Settings window (App menu › Settings, ⌘,) with one tab per area. iOS: one list in a sheet.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        TabView {
            Form { SyncSection(); LockSection(); DataSection() }
                .formStyle(.grouped)
                .tabItem { Label("Allgemein", systemImage: "gearshape") }
            EnableBankingSetupView()
                .tabItem { Label("Bank", systemImage: "building.columns") }
            DataExportView()
                .tabItem { Label("Backup", systemImage: "externaldrive") }
            PrivacyReportView()
                .tabItem { Label("Datenschutz", systemImage: "hand.raised") }
            TipJarView()
                .tabItem { Label("Unterstützen", systemImage: "heart") }
            Form { AboutSection() }
                .formStyle(.grouped)
                .tabItem { Label("Über", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 520)
        .banner(model)
        #else
        Form {
            SyncSection()
            LockSection()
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
            Section {
                NavigationLink {
                    DataExportView()
                } label: {
                    Label("Backup & Export", systemImage: "externaldrive")
                }
            }
            DataSection()
            AboutSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Einstellungen")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
        }
        #endif
    }
}

private struct SyncSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("iCloudSyncEnabled") private var iCloudSync = true

    var body: some View {
        Section {
            Toggle("Mit iCloud synchronisieren", isOn: $iCloudSync)
                .onChange(of: iCloudSync) { _, enabled in
                    if enabled { model.cloud.startIfEnabled() } else { model.cloud.stop() }
                }
            #if os(iOS)
            NavigationLink("Was Apple über dich sieht") { PrivacyReportView() }
            #endif
        } header: {
            Text("Synchronisation")
        } footer: {
            Text("Deine Daten werden auf dem Gerät verschlüsselt, bevor sie in iCloud gespeichert werden. Weder Apple noch wltr.digital können sie lesen.")
        }
    }
}

private struct LockSection: View {
    @Environment(AppLock.self) private var lock
    @State private var working = false

    var body: some View {
        @Bindable var lock = lock
        Section {
            Toggle("App-Sperre", isOn: Binding(get: { lock.isEnabled }, set: { enabled in
                working = true
                Task { await lock.setEnabled(enabled); working = false }
            }))
            .disabled(working)
            if lock.isEnabled {
                Picker("Sperren", selection: $lock.timeout) {
                    ForEach(AppLock.Timeout.allCases) { Text($0.title).tag($0) }
                }
            }
            if let error = lock.lastError, !lock.isLocked {
                Text(verbatim: error).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Sicherheit")
        } footer: {
            Text("Fragt nach Face ID, Touch ID oder dem Gerätecode – beim Start und wenn Talareno länger als die gewählte Zeit im Hintergrund war.")
        }
    }
}

private struct DataSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Beispieldaten") {
            if model.hasDemoData {
                Button("Beispieldaten entfernen", role: .destructive) { model.removeDemoData() }
            } else {
                Button("Beispieldaten laden") { model.loadDemoData() }
            }
        }
    }
}

private struct AboutSection: View {
    #if os(macOS)
    @State private var showsAcknowledgements = false
    #endif

    var body: some View {
        Section {
            #if os(iOS)
            NavigationLink {
                TipJarView()
            } label: {
                Label("Talareno unterstützen", systemImage: "heart")
            }
            #endif
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            Link("Talareno bewerten", destination: URL(string: "https://apps.apple.com/app/id6846884589?action=write-review")!)
            Link("Support kontaktieren", destination: URL(string: "mailto:moritz@wltr.digital?subject=Talareno")!)
            Link("Datenschutzerklärung", destination: URL(string: "https://wltr.digital/de/rechtliches/datenschutz-talareno")!)
            Link("Nutzungsbedingungen", destination: URL(string: "https://wltr.digital/de/rechtliches/nutzungsbedingungen-talareno")!)
            Link("Quellcode (MPL-2.0)", destination: URL(string: "https://github.com/Nevercold/talareno")!)
            #if os(macOS)
            // The settings tabs have no navigation stack.
            Button("Danksagungen") { showsAcknowledgements = true }
                .sheet(isPresented: $showsAcknowledgements) {
                    NavigationStack {
                        AcknowledgementsView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { showsAcknowledgements = false } }
                            }
                    }
                    .frame(width: 520, height: 460)
                }
            #else
            NavigationLink("Danksagungen") { AcknowledgementsView() }
            #endif
        } header: {
            Text("Über Talareno")
        }
    }
}
