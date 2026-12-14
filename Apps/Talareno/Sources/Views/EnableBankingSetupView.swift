// SPDX-License-Identifier: MPL-2.0

import AuthenticationServices
import Banking
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// Guided setup for the optional Enable Banking "direct mode" (docs/architecture.md).
/// Honest about the effort: this is for technically confident people.
struct EnableBankingSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var applicationID = ""
    @State private var hasKey = false
    @State private var certificatePEM: String?
    @State private var banks: [ASPSP] = []
    @State private var bankFilter = ""
    @State private var confirmsNewKey = false
    @State private var copiedCertificate = false
    @State private var copiedFieldID: String?
    private let keyStore = SigningKeyStore()

    private var bank: BankConnector { model.bank }

    var body: some View {
        Form {
            Section {
                Text("Mit Enable Banking ruft Talareno deine Umsätze direkt bei deiner Bank ab – ohne Server dazwischen. Dafür legst du einmalig ein eigenes, kostenloses Enable-Banking-Konto an. Rechne mit etwa zehn Minuten.")
                    .font(.callout)
            } footer: {
                if bank.links.isEmpty {
                    Text("Schlüssel und Bankanmeldung bleiben auf dem Gerät, auf dem du sie einrichtest. Die Umsätze kommen über iCloud auf alle deine Geräte – richte die Verbindung deshalb nur auf einem Gerät ein, zum Beispiel auf dem iPhone.")
                }
            }

            if !bank.links.isEmpty {
                Section("Verbunden") {
                    ForEach(bank.links) { link in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(link.bankName)
                            Group {
                                if let validUntil = link.validUntil {
                                    Text("Freigabe bis \(validUntil.formatted(date: .abbreviated, time: .omitted))")
                                }
                                let names = link.accountIDs.compactMap { model.account($0)?.name }
                                if !names.isEmpty {
                                    Text(names.formatted(.list(type: .and)))
                                } else if link.needsSplit {
                                    Text("Wird beim nächsten Abruf in einzelne Konten aufgeteilt")
                                }
                                if let lastFetch = link.lastFetch {
                                    Text("Zuletzt abgerufen \(lastFetch.formatted(.relative(presentation: .named)))")
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Trennen", role: .destructive) { Task { await bank.disconnect(link) } }
                        }
                    }
                    Button("Jetzt abrufen") { Task { await bank.refreshAll(userInitiated: true) } }
                }
            }

            Section("1 · Schlüssel erzeugen") {
                if hasKey {
                    Label("Schlüssel liegt sicher im Schlüsselbund", systemImage: "checkmark.seal")
                    if let certificatePEM {
                        Button {
                            Clipboard.copy(certificatePEM)
                            copiedCertificate = true
                        } label: {
                            Label(copiedCertificate ? "Zertifikat kopiert" : "Zertifikat kopieren",
                                  systemImage: copiedCertificate ? "checkmark" : "doc.on.doc")
                        }
                        ShareLink("Als Datei sichern oder teilen", item: CertificateFile(pem: certificatePEM),
                                  preview: SharePreview("Talareno.pem"))
                        DisclosureGroup("Zertifikat anzeigen") {
                            Text(certificatePEM)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    Button("Neuen Schlüssel erzeugen", role: .destructive) { confirmsNewKey = true }
                } else {
                    Button("Schlüssel erzeugen", action: generateKey)
                }
            }

            Section {
                Link("Enable Banking Control Panel öffnen", destination: URL(string: "https://enablebanking.com/cp/applications")!)
                Text("Wähle „Production“ und „Generate outside the browser and import public certificate“. Übernimm dann diese Werte – in der Reihenfolge des Formulars:")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(FormValue.all) { value in
                    CopyRow(value: value, copiedID: $copiedFieldID)
                }
                Text("Bei „Email for data protection matters“ trägst du deine eigene E-Mail-Adresse ein. Als Letztes das Zertifikat aus Schritt 1 einfügen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("2 · App bei Enable Banking registrieren")
            }

            Section {
                TextField("Application-ID", text: $applicationID)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: applicationID) { _, value in bank.applicationID = value }
                #if os(iOS)
                Button("Aus Zwischenablage einfügen", systemImage: "doc.on.clipboard") {
                    if let text = UIPasteboard.general.string { applicationID = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                #endif
            } header: {
                Text("Application-ID")
            } footer: {
                Text("Nach „Register“ zeigt Enable Banking die ID deiner App. Verknüpfe danach im Control Panel deine Konten („Activate by linking accounts“) – nur verknüpfte Konten liefern Daten. Das gibt der App nur die Erlaubnis; die Umsätze holst du in Schritt 3.")
            }

            Section {
                if banks.isEmpty {
                    Button("Banken laden", action: loadBanks)
                        .disabled(!bank.isConfigured)
                } else {
                    TextField("Bank suchen", text: $bankFilter)
                    ForEach(banks.filter { bankFilter.isEmpty || $0.name.localizedStandardContains(bankFilter) }.prefix(50), id: \.self) { aspsp in
                        Button(aspsp.name) {
                            Task { await bank.connect(bank: aspsp, using: webAuthenticationSession) }
                        }
                    }
                }
            } header: {
                Text("3 · Bank verbinden")
            } footer: {
                Text("Wähle deine Bank und melde dich dort an. Jedes freigegebene Konto – auch Unterkonten wie Spaces oder Tagesgeld – bekommt ein eigenes Konto in Talareno; Konten mit gleicher IBAN werden wiederverwendet. Danach lädt Talareno die Umsätze der letzten 90 Tage und hält sie aktuell.")
            }

            if let status = bank.status {
                Section { Text(status).font(.footnote) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Bankverbindung")
        .disabled(bank.isWorking)
        .overlay { if bank.isWorking { ProgressView() } }
        .confirmationDialog("Neuen Schlüssel erzeugen?", isPresented: $confirmsNewKey, titleVisibility: .visible) {
            Button("Neuen Schlüssel erzeugen", role: .destructive, action: generateKey)
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der alte Schlüssel wird gelöscht. Du musst das neue Zertifikat bei Enable Banking hochladen, bevor Abrufe wieder funktionieren.")
        }
        .onAppear {
            applicationID = bank.applicationID
            loadKeyState()
        }
    }

    private func loadKeyState() {
        do {
            if let key = try keyStore.load() {
                hasKey = true
                certificatePEM = SelfSignedCertificate.pem(try SelfSignedCertificate.make(for: key))
            }
        } catch {
            bank.status = "Schlüssel konnte nicht gelesen werden: \(error.localizedDescription)"
        }
    }

    private func generateKey() {
        do {
            let key = try keyStore.generate()
            certificatePEM = SelfSignedCertificate.pem(try SelfSignedCertificate.make(for: key))
            hasKey = true
            bank.status = "Schlüssel erzeugt. Lade das Zertifikat bei Enable Banking hoch."
        } catch {
            bank.status = "Schlüssel konnte nicht erzeugt werden: \(error.localizedDescription)"
        }
    }

    private func loadBanks() {
        Task {
            do {
                banks = try await bank.client().banks(country: "DE").sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            } catch {
                bank.status = BankConnector.describe(error)
            }
        }
    }
}

/// The public certificate as a `.pem` file for "Save to Files" or AirDrop.
struct CertificateFile: Transferable {
    let pem: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .x509Certificate) { file in
            let url = FileManager.default.temporaryDirectory.appending(path: "Talareno.pem")
            try Data(file.pem.utf8).write(to: url, options: [.atomic])
            return SentTransferredFile(url)
        }
        ProxyRepresentation(exporting: \.pem)
    }
}

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// Values for the Enable Banking registration form, in the form's order.
struct FormValue: Identifiable {
    let id: String
    let label: String
    let value: String

    @MainActor static let all: [FormValue] = [
        FormValue(id: "name", label: "Application name", value: "Talareno (privat)"),
        FormValue(id: "redirect", label: "Allowed redirect URLs", value: BankConnector.redirectURL.absoluteString),
        FormValue(id: "description", label: "Application description", value: "Personal use: the Talareno app reads my own linked accounts on my own devices."),
        FormValue(id: "privacy", label: "Privacy URL", value: "https://wltr.digital/de/rechtliches/datenschutz-talareno"),
        FormValue(id: "terms", label: "Terms URL", value: "https://wltr.digital/de/rechtliches/nutzungsbedingungen-talareno"),
    ]
}

/// One labelled value with a copy button; shows a checkmark after copying.
struct CopyRow: View {
    let value: FormValue
    @Binding var copiedID: String?

    var body: some View {
        Button {
            Clipboard.copy(value.value)
            copiedID = value.id
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(value.label).font(.footnote).foregroundStyle(.secondary)
                    Text(value.value).foregroundStyle(.primary).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Image(systemName: copiedID == value.id ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(.tint)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(value.label): \(value.value)")
        .accessibilityHint(copiedID == value.id ? "Kopiert" : "Tippen zum Kopieren")
    }
}
