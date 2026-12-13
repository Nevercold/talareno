// SPDX-License-Identifier: MPL-2.0

import SwiftUI

/// Honest list of what others can see (docs/architecture.md, principle 7 "Ehrlich").
struct PrivacyReportView: View {
    var body: some View {
        Form {
            Section {
                Label("Beträge, Namen, Verwendungszwecke, Kategorien", systemImage: "lock.fill")
                Label("Kontodaten, Belege, Notizen", systemImage: "lock.fill")
                Label("Welcher Umsatz zu welchem Konto gehört", systemImage: "lock.fill")
            } header: {
                Text("Nur auf deinen Geräten lesbar")
            } footer: {
                Text("Diese Daten werden auf dem Gerät mit deinem eigenen Schlüssel verschlüsselt, bevor sie in iCloud landen – auch ohne „Erweiterten Datenschutz“.")
            }

            Section {
                Label("Deine Apple-ID und dass du Talareno nutzt", systemImage: "person.crop.circle")
                Label("Anzahl und Größe der gespeicherten Einträge", systemImage: "number")
                Label("Wann Einträge geändert wurden", systemImage: "clock")
            } header: {
                Text("Apple sieht")
            }

            Section {
                Label("Konten, Salden und Umsätze, die du abrufst", systemImage: "building.columns")
            } header: {
                Text("Enable Banking und deine Bank sehen")
            } footer: {
                Text("Nur wenn du die optionale Bankverbindung nutzt. Technisch notwendig, weil die Daten von deiner Bank kommen.")
            }

            Section {
                Text("wltr.digital betreibt keinen Server mit deinen Daten. Beim Verbinden einer Bank sieht nur der Webhoster der Rückleitungsseite einen einmaligen Code und deine IP-Adresse.")
            } header: {
                Text("wltr.digital")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Was andere sehen")
    }
}
