// SPDX-License-Identifier: MPL-2.0

import FoundationModels
import Insights
import SwiftUI

/// Draft of a cancellation letter for a detected contract. The person reviews, edits and sends it
/// themselves (docs/architecture.md). Works without Apple Intelligence (template); with it, the wording
/// can be polished on device.
struct CancellationLetterView: View {
    @Environment(\.dismiss) private var dismiss
    let payment: RecurringPayment

    @State private var name = ""
    @State private var customerNumber = ""
    @State private var letter = ""
    @State private var isPolishing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Angaben") {
                    TextField("Dein Name", text: $name)
                        .textContentType(.name)
                    TextField("Kunden- oder Vertragsnummer", text: $customerNumber)
                }
                Section {
                    TextEditor(text: $letter)
                        .frame(minHeight: 260)
                        .font(.body)
                } header: {
                    Text("Entwurf")
                } footer: {
                    Text("Prüfe Empfängeradresse, Fristen und Vertragsnummer. Talareno verschickt nichts – du sendest das Schreiben selbst. Das ist keine Rechtsberatung.")
                }
                Section {
                    ShareLink("Teilen oder senden", item: letter)
                    if AIAssistant.isAvailable {
                        Button {
                            polish()
                        } label: {
                            if isPolishing { ProgressView() } else { Label("Mit Apple Intelligence formulieren", systemImage: "apple.intelligence") }
                        }
                        .disabled(isPolishing)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Kündigung \(payment.displayName)")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
            .onAppear { if letter.isEmpty { letter = template } }
            .onChange(of: name) { letter = template }
            .onChange(of: customerNumber) { letter = template }
        }
    }

    private var template: String {
        let today = Date().formatted(date: .long, time: .omitted)
        return """
        \(name.isEmpty ? "[Dein Name]" : name)
        [Deine Adresse]

        \(payment.displayName)
        [Adresse des Anbieters]

        \(today)

        Kündigung meines Vertrags\(customerNumber.isEmpty ? "" : " – Kunden-/Vertragsnummer \(customerNumber)")

        Sehr geehrte Damen und Herren,

        hiermit kündige ich meinen Vertrag fristgerecht zum nächstmöglichen Zeitpunkt.

        Bitte bestätigen Sie mir die Kündigung sowie das Vertragsende schriftlich. Einer weiteren Nutzung meiner Daten zu Werbezwecken widerspreche ich.

        Mit freundlichen Grüßen
        \(name.isEmpty ? "[Dein Name]" : name)
        """
    }

    private func polish() {
        isPolishing = true
        Task {
            defer { isPolishing = false }
            let session = LanguageModelSession(
                model: .default,
                instructions: "Überarbeite deutsche Kündigungsschreiben höflich und klar. Behalte alle Platzhalter in eckigen Klammern, Namen, Nummern und Daten exakt bei. Füge keine neuen Fakten hinzu."
            )
            if let response = try? await session.respond(to: letter) {
                letter = response.content
            }
        }
    }
}
