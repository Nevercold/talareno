// SPDX-License-Identifier: MPL-2.0

import Encryption
import Importing
import Storage
import SwiftUI

/// Members, join requests, invitations, own IBAN for GiroCode, leaving.
struct GroupMembersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID

    @State private var newName = ""
    @State private var myIBAN = ""
    @State private var isCreatingInvite = false
    @State private var inviteError: String?
    @State private var memberToRemove: GroupMember?
    @State private var confirmsLeave = false

    var body: some View {
        NavigationStack {
            if let detail = model.groupStore.detail(groupID) {
                Form {
                    if detail.local?.ownerLeft == true {
                        Section {
                            Button("Als meine Gruppe weiterführen") {
                                _ = model.groupStore.continueAsOwner(groupID)
                                dismiss()
                            }
                        } footer: {
                            Text("Der Besitzer hat die Gruppe gelöscht. Du kannst deine Kopie mit allen Ausgaben als neue Gruppe weiterführen und die anderen neu einladen.")
                        }
                    }

                    if !detail.joinRequests.isEmpty {
                        Section {
                            ForEach(detail.joinRequests) { request in
                                JoinRequestRow(request: request)
                            }
                        } header: {
                            Text("Möchten beitreten")
                        } footer: {
                            Text("Erst nach deiner Bestätigung kann die Person die Gruppe entschlüsseln. Wenn du sichergehen willst, vergleicht den Code: Er steht auch auf ihrem Gerät.")
                        }
                    }

                    if detail.isOwner, detail.local?.ownerLeft != true {
                        inviteSection(detail)
                    }

                    Section("Mitglieder") {
                        ForEach(detail.members) { member in
                            memberRow(member, detail: detail)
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
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        if detail.pot == nil {
                            Button("Reisekasse anlegen", systemImage: "eurosign.bank.building") {
                                model.groupStore.addPot(to: groupID)
                            }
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
                        Button(detail.isOwner ? "Gruppe für alle löschen" : "Gruppe verlassen", role: .destructive) {
                            confirmsLeave = true
                        }
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Mitglieder")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
                .confirmationDialog("\(memberToRemove?.name ?? "") entfernen?", isPresented: .init(
                    get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }
                ), titleVisibility: .visible) {
                    Button("Entfernen", role: .destructive) {
                        if let member = memberToRemove { Task { await model.groupStore.remove(member, from: detail) } }
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Bisherige Ausgaben bleiben erhalten. Nutzt die Person die App, bekommt die Gruppe einen neuen Schlüssel und sie sieht keine neuen Einträge mehr.")
                }
                .confirmationDialog(detail.isOwner ? "Gruppe für alle löschen?" : "Gruppe verlassen?", isPresented: $confirmsLeave, titleVisibility: .visible) {
                    Button(detail.isOwner ? "Für alle löschen" : "Verlassen", role: .destructive) {
                        Task { await model.groupStore.leave(groupID) }
                        dismiss()
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text(detail.isOwner
                         ? "Die Gruppe verschwindet bei allen Mitgliedern. Sie können ihre Kopie als eigene Gruppe weiterführen."
                         : "Die Gruppe wird von deinen Geräten entfernt. Die anderen behalten alle Einträge.")
                }
            }
        }
    }

    @ViewBuilder
    private func inviteSection(_ detail: GroupStore.Detail) -> some View {
        Section {
            ShareLink(item: GroupShareItem(groupID: groupID),
                      preview: SharePreview(detail.group.name, image: Image(systemName: detail.group.symbol))) {
                Label("Über Nachrichten einladen", systemImage: "message")
            }
            .disabled(!model.cloud.isRunning)

            if let link = detail.local?.inviteURL, let url = URL(string: link) {
                ShareLink(item: url, subject: Text("Talareno: \(detail.group.name)"),
                          message: Text("Komm in unsere Gruppe „\(detail.group.name)“ in Talareno.")) {
                    Label("Einladungslink teilen", systemImage: "link")
                }
            } else {
                Button {
                    isCreatingInvite = true
                    Task {
                        inviteError = await model.cloud.createInvitation(for: detail.group)
                        isCreatingInvite = false
                    }
                } label: {
                    if isCreatingInvite { ProgressView() } else { Label("Einladungslink erstellen", systemImage: "link.badge.plus") }
                }
                .disabled(!model.cloud.isRunning)
                if let inviteError {
                    Label(inviteError, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Einladen")
        } footer: {
            Text(model.cloud.isRunning
                 ? "Über Nachrichten bestätigst du jeden Beitritt selbst. Ein Einladungslink enthält den Schlüssel: Wer ihn hat, kann sofort beitreten – teile ihn nur mit den Leuten, die dazugehören."
                 : "Zum Einladen muss die iCloud-Synchronisation eingeschaltet sein (Einstellungen).")
        }
    }

    private func memberRow(_ member: GroupMember, detail: GroupStore.Detail) -> some View {
        HStack {
            if member.isPot {
                Label(member.name, systemImage: "eurosign.bank.building")
            } else {
                Text(member.name)
            }
            if member.id == detail.local?.myMemberID {
                Text("du").font(.footnote).foregroundStyle(.secondary)
            } else if member.isPlaceholder {
                Text("ohne App").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if detail.local?.myMemberID == nil, !member.isPot {
                Button("Das bin ich") { model.groupStore.setMe(member.id, in: groupID) }
                    .buttonStyle(.borderless)
            }
        }
        .contextMenu {
            if member.id != detail.local?.myMemberID {
                Button("Entfernen", systemImage: "person.badge.minus", role: .destructive) { memberToRemove = member }
            }
        }
        .swipeActions {
            if member.id != detail.local?.myMemberID {
                if member.userRecordName == nil && member.publicKey == nil {
                    // No app, nothing to revoke: remove right away (the row animates out for good).
                    Button("Entfernen", role: .destructive) { Task { await model.groupStore.remove(member, from: detail) } }
                } else {
                    // Asks first; a destructive swipe would slide the row out and snap it back while the dialog shows.
                    Button("Entfernen") { memberToRemove = member }
                        .tint(.red)
                }
            }
        }
    }
}

private struct JoinRequestRow: View {
    @Environment(AppModel.self) private var model
    let request: GroupJoinRequest
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.name).font(.headline)
            Text("Code \(SafetyCode.code(for: request.publicKey))")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack {
                Button("Bestätigen") { run { await model.groupStore.approve(request) } }
                    .buttonStyle(.borderedProminent)
                Button("Ablehnen", role: .destructive) { run { await model.groupStore.decline(request) } }
                    .buttonStyle(.bordered)
            }
            .disabled(isWorking)
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        isWorking = true
        Task {
            await work()
            isWorking = false
        }
    }
}
