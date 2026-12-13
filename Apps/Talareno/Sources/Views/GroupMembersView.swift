// SPDX-License-Identifier: MPL-2.0

import Importing
import Storage
import SwiftUI

/// Members, placeholders, own IBAN for GiroCode, invitation link.
struct GroupMembersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID

    @State private var newName = ""
    @State private var myIBAN = ""
    @State private var isCreatingInvite = false

    var body: some View {
        NavigationStack {
            if let detail = model.groupStore.detail(groupID) {
                Form {
                    Section {
                        if let link = detail.local?.inviteURL, let url = URL(string: link) {
                            ShareLink(item: url, subject: Text("Talareno: \(detail.group.name)"),
                                      message: Text("Komm in unsere Gruppe „\(detail.group.name)“ in Talareno.")) {
                                Label("Einladungslink teilen", systemImage: "square.and.arrow.up")
                            }
                        } else if detail.local?.isOwner == true {
                            Button {
                                isCreatingInvite = true
                                Task {
                                    await model.cloud.createInvitation(for: detail.group)
                                    isCreatingInvite = false
                                }
                            } label: {
                                if isCreatingInvite { ProgressView() } else { Label("Einladungslink erstellen", systemImage: "link.badge.plus") }
                            }
                            .disabled(!model.cloud.isRunning)
                        }
                    } header: {
                        Text("Einladen")
                    } footer: {
                        Text(model.cloud.isRunning
                             ? "Wer den Link hat, kann der Gruppe beitreten und alle Ausgaben sehen. Teile ihn nur mit den Leuten, die dazugehören. Der Schlüssel zum Entschlüsseln steckt im Link und gelangt nie an einen Server."
                             : "Zum Einladen muss die iCloud-Synchronisation eingeschaltet sein (Einstellungen).")
                    }

                    Section("Mitglieder") {
                        ForEach(detail.members) { member in
                            HStack {
                                Text(member.name)
                                if member.id == detail.local?.myMemberID {
                                    Text("du").font(.footnote).foregroundStyle(.secondary)
                                } else if member.isPlaceholder {
                                    Text("ohne App").font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if detail.local?.myMemberID == nil {
                                    Button("Das bin ich") { model.groupStore.setMe(member.id, in: groupID) }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                        if detail.local?.myMemberID == nil {
                            Button("Ich bin neu in der Gruppe") {
                                let name = UserDefaults.standard.string(forKey: "groupDisplayName") ?? ""
                                model.groupStore.addMe(name: name.isEmpty ? "Ich" : name, to: groupID)
                            }
                        }
                        HStack {
                            TextField("Person ohne App hinzufügen", text: $newName)
                            Button("Hinzufügen") {
                                model.groupStore.addPlaceholder(name: newName.trimmingCharacters(in: .whitespaces), to: groupID)
                                newName = ""
                            }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    if var me = detail.me {
                        Section {
                            TextField("Deine IBAN (optional)", text: $myIBAN)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.characters)
                                #endif
                                .onAppear { myIBAN = me.iban ?? "" }
                            Button("Sichern") {
                                me.iban = myIBAN.isEmpty ? nil : IBAN.normalize(myIBAN)
                                model.groupStore.save(me)
                            }
                            .disabled(!myIBAN.isEmpty && !IBAN.isValid(myIBAN))
                        } footer: {
                            Text("Mit deiner IBAN können die anderen dir per GiroCode Geld überweisen. Sie ist nur für Mitglieder dieser Gruppe sichtbar.")
                        }
                    }

                    Section {
                        Button(detail.group.isArchived ? "Gruppe wieder aktivieren" : "Gruppe archivieren") {
                            model.groupStore.archive(detail.group, !detail.group.isArchived)
                        }
                        Button("Gruppe auf diesem Gerät entfernen", role: .destructive) {
                            model.groupStore.leave(groupID)
                            dismiss()
                        }
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Mitglieder")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            }
        }
    }
}
