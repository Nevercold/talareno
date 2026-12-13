// SPDX-License-Identifier: MPL-2.0

import Encryption
import SwiftUI
import UniformTypeIdentifiers

/// Encrypted backup (protection against losing the iCloud Keychain, docs/architecture.md) and CSV export.
struct DataExportView: View {
    @Environment(AppModel.self) private var model
    @State private var passphrase = ""
    @State private var passphraseRepeat = ""
    @State private var exportDocument: DataDocument?
    @State private var exportName = ""
    @State private var exportType: UTType = .data
    @State private var showsExporter = false
    @State private var showsImporter = false
    @State private var importedData: Data?
    @State private var restorePassphrase = ""
    @State private var taxYear = Calendar.current.component(.year, from: Date()) - 1

    private var passphraseValid: Bool {
        passphrase.count >= PassphraseCipher.minimumPassphraseLength && passphrase == passphraseRepeat
    }

    var body: some View {
        Form {
            Section {
                SecureField("Passwort (mind. \(PassphraseCipher.minimumPassphraseLength) Zeichen)", text: $passphrase)
                    .textContentType(.newPassword)
                SecureField("Passwort wiederholen", text: $passphraseRepeat)
                    .textContentType(.newPassword)
                Button("Verschlüsseltes Backup sichern", action: exportBackup)
                    .disabled(!passphraseValid)
            } header: {
                Text("Backup")
            } footer: {
                Text("Das Backup enthält alle Konten, Umsätze, Kategorien und Budgets, verschlüsselt mit deinem Passwort. Ohne dieses Passwort kann es niemand öffnen – auch wir nicht. Belege sind noch nicht enthalten.")
            }

            Section {
                Button("Backup wiederherstellen …") { showsImporter = true }
                if importedData != nil {
                    SecureField("Passwort des Backups", text: $restorePassphrase)
                    Button("Wiederherstellen", action: restore)
                        .disabled(restorePassphrase.isEmpty)
                }
            } footer: {
                Text("Vorhandene Daten bleiben erhalten; Einträge aus dem Backup werden ergänzt oder aktualisiert.")
            }

            Section {
                Picker("Steuerjahr", selection: $taxYear) {
                    let current = Calendar.current.component(.year, from: Date())
                    ForEach((current - 5...current).reversed(), id: \.self) { Text(String($0)).tag($0) }
                }
                Button("Steuerrelevante Umsätze exportieren", action: exportTax)
            } header: {
                Text("Steuer")
            } footer: {
                Text("Alle als steuerlich relevant markierten Umsätze des Jahres, nach Art gruppiert und summiert – zum Beispiel für deine Steuererklärung.")
            }

            Section {
                Button("Alle Umsätze als CSV exportieren", action: exportCSV)
            } header: {
                Text("Export")
            } footer: {
                Text("Für Steuerberatung oder Tabellenkalkulation. Die CSV-Datei ist nicht verschlüsselt.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Backup & Export")
        .fileExporter(isPresented: $showsExporter, document: exportDocument, contentType: exportType, defaultFilename: exportName) { result in
            switch result {
            case .success: model.show("Datei gesichert.")
            case let .failure(error): model.show("Sichern fehlgeschlagen: \(error.localizedDescription)", isError: true)
            }
            passphrase = ""
            passphraseRepeat = ""
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.data]) { result in
            guard case let .success(url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            importedData = try? Data(contentsOf: url)
        }
        .banner(model)
    }

    private var dateStamp: String { Date().formatted(.iso8601.year().month().day()) }

    private func exportBackup() {
        do {
            let sealed = try PassphraseCipher.seal(model.database.makeBackup(), passphrase: passphrase)
            exportDocument = DataDocument(data: sealed)
            exportName = "Talareno-Backup-\(dateStamp).talareno"
            exportType = .data
            showsExporter = true
        } catch {
            model.show("Backup konnte nicht erstellt werden: \(error.localizedDescription)", isError: true)
        }
    }

    private func exportCSV() {
        do {
            exportDocument = DataDocument(data: try model.database.exportCSV())
            exportName = "Talareno-Umsaetze-\(dateStamp).csv"
            exportType = .commaSeparatedText
            showsExporter = true
        } catch {
            model.show("Export fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    private func exportTax() {
        do {
            exportDocument = DataDocument(data: try model.database.exportTaxCSV(year: taxYear))
            exportName = "Talareno-Steuer-\(taxYear).csv"
            exportType = .commaSeparatedText
            showsExporter = true
        } catch {
            model.show("Export fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    private func restore() {
        guard let importedData else { return }
        do {
            let plaintext = try PassphraseCipher.open(importedData, passphrase: restorePassphrase)
            let count = try model.database.restoreBackup(plaintext)
            model.cloud.localChangesDidHappen()
            model.refresh()
            model.show("\(count) Einträge wiederhergestellt.")
            self.importedData = nil
            restorePassphrase = ""
        } catch EncryptionError.authenticationFailed {
            model.show("Falsches Passwort oder beschädigte Datei.", isError: true)
        } catch {
            model.show("Wiederherstellen fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }
}

/// Wraps raw bytes for `fileExporter`.
struct DataDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data, .commaSeparatedText]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
