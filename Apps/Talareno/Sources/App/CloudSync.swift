// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage
import Sync
#if os(macOS)
import Security
#endif

/// Starts and feeds the CloudKit sync when the user has it enabled (default) and the build
/// carries the iCloud entitlement.
@MainActor
final class CloudSync {
    nonisolated static let containerIdentifier = "iCloud.digital.wltr.talareno"

    private var coordinator: SyncCoordinator?
    private weak var model: AppModel?

    var isRunning: Bool { coordinator != nil }

    init(model: AppModel) {
        self.model = model
    }

    func startIfEnabled() {
        guard coordinator == nil,
              UserDefaults.standard.object(forKey: "iCloudSyncEnabled") as? Bool ?? true,
              Self.hasCloudKitEntitlement
        else { return }
        guard let model else { return }
        do {
            let coordinator = try SyncCoordinator(database: model.database, keys: KeychainKeyStore(), containerIdentifier: Self.containerIdentifier)
            coordinator.receiptFiles = model.receiptFiles
            coordinator.onNotice = { [weak self] notice in
                Task { @MainActor in self?.handle(notice) }
            }
            #if DEBUG
            // Schema mode: only create the Development schema, never run the normal sync – a Debug
            // build shares its local database with the TestFlight build but talks to another environment.
            if ProcessInfo.processInfo.environment["TALARENO_SEED_SCHEMA"] == "1" {
                Task {
                    do {
                        try await coordinator.seedDevelopmentSchema()
                        model.show("CloudKit-Schema (Development) angelegt.")
                    } catch {
                        model.show("Schema anlegen fehlgeschlagen: \(error.localizedDescription)", isError: true)
                    }
                }
                return
            }
            #endif
            try coordinator.start()
            self.coordinator = coordinator
        } catch {
            model.show("iCloud-Sync konnte nicht gestartet werden: \(error.localizedDescription)", isError: true)
        }
    }

    func stop() {
        coordinator = nil
    }

    /// Call after every local write.
    func localChangesDidHappen() {
        try? coordinator?.enqueueLocalChanges()
    }

    /// Creates the invitation link for a group this user owns and remembers it locally.
    /// Returns the error text when it failed (shown in the members sheet, where the banner is hidden).
    @discardableResult
    func createInvitation(for group: GroupRecord) async -> String? {
        guard let model else { return nil }
        guard let coordinator else {
            return String(localized: "Für Einladungen muss die iCloud-Synchronisation eingeschaltet sein.")
        }
        do {
            let url = try await coordinator.createInvitation(groupID: group.id)
            var local = try model.database.groupLocal(group.id) ?? GroupLocal(groupID: group.id, myMemberID: nil, zoneOwnerName: nil)
            local.inviteURL = url.absoluteString
            try model.database.saveLocal(local)
            model.refresh()
            return nil
        } catch {
            return String(localized: "Einladungslink konnte nicht erstellt werden: \(error.localizedDescription)")
        }
    }

    /// Joins a group from an invitation link. Returns the group id on success.
    func acceptInvitation(_ url: URL) async -> UUID? {
        guard let model else { return nil }
        guard let invitation = GroupInvitation(url: url) else {
            model.show("Dieser Einladungslink ist ungültig oder unvollständig.", isError: true)
            return nil
        }
        guard let coordinator else {
            model.show("Zum Beitreten muss die iCloud-Synchronisation eingeschaltet sein.", isError: true)
            return nil
        }
        do {
            let groupID = try await coordinator.acceptInvitation(invitation)
            model.refresh()
            model.show("Du bist der Gruppe beigetreten. Wähle unter „Mitglieder“, wer du bist.")
            return groupID
        } catch {
            model.show("Beitreten fehlgeschlagen: \(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func currentUserRecordName() async -> String? {
        try? await coordinator?.currentUserRecordName()
    }

    func syncNow() async {
        try? await coordinator?.syncNow()
        model?.refresh()
    }

    private func handle(_ notice: SyncCoordinator.Notice) {
        guard let model else { return }
        switch notice {
        case .remoteChanges:
            model.refresh()
        case .quotaExceeded:
            model.show("Sync pausiert: Dein iCloud-Speicher ist voll. Du kannst lokal weiterarbeiten.", isError: true)
        case .cloudDataReset:
            model.show("Die iCloud-Schlüssel wurden zurückgesetzt. Deine Daten werden von diesem Gerät neu hochgeladen.")
        case let .accountChanged(signedOut):
            model.pendingAccountChange = signedOut ? .signedOut : .switched
        case .waitingForKey:
            model.show("Einige Daten warten noch auf den Schlüssel aus dem iCloud-Schlüsselbund. Das löst sich meist von selbst.")
        case let .error(text):
            model.show("Sync-Fehler: \(text)", isError: true)
        case let .removedFromGroup(name):
            model.refresh()
            model.show("Du bist nicht mehr Mitglied von „\(name)“.")
        case let .groupOwnerLeft(name):
            model.refresh()
            model.show("„\(name)“ wurde vom Besitzer gelöscht. Du kannst die Gruppe selbst weiterführen.")
        case let .joinRequest(group, name):
            model.refresh()
            model.show("\(name) möchte „\(group)“ beitreten. Bestätige es unter Mitglieder.")
        case let .joinedGroup(groupID, myName):
            model.refresh()
            model.groupStore.joined(groupID, myName: myName)
        }
    }

    // MARK: Groups

    func rotateGroupKey(_ groupID: UUID, removing memberID: UUID?) async throws {
        guard let coordinator else { throw CloudSyncError.notRunning }
        try await coordinator.rotateGroupKey(groupID: groupID, removing: memberID)
    }

    func prepareCollaborationShare(_ groupID: UUID) async throws -> CKShare {
        guard let coordinator else { throw CloudSyncError.notRunning }
        return try await coordinator.prepareCollaborationShare(groupID: groupID)
    }

    var container: CKContainer { CKContainer(identifier: Self.containerIdentifier) }

    /// A share accepted from Messages, Mail … (system callback).
    func acceptShare(_ metadata: CKShare.Metadata) async {
        guard let model else { return }
        guard let coordinator else {
            model.show("Zum Beitreten muss die iCloud-Synchronisation eingeschaltet sein.", isError: true)
            return
        }
        do {
            let name = UserDefaults.standard.string(forKey: "groupDisplayName") ?? ""
            try await coordinator.acceptShare(metadata, displayName: name)
            model.refresh()
            if !coordinator.pendingJoins().isEmpty {
                model.show("Beitritt angefragt. Sobald der Besitzer bestätigt, erscheint die Gruppe.")
            }
        } catch {
            model.show("Beitreten fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    func pendingJoins() -> [PendingJoin] { coordinator?.pendingJoins() ?? [] }

    /// On a cold start the share can arrive before sync has started.
    func acceptShareWhenReady(_ metadata: CKShare.Metadata) async {
        startIfEnabled()
        for _ in 0..<20 where coordinator == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        await acceptShare(metadata)
    }

    func approveJoinRequest(_ id: UUID) async throws {
        guard let coordinator else { throw CloudSyncError.notRunning }
        try await coordinator.approveJoinRequest(id)
    }

    func declineJoinRequest(_ id: UUID) async throws {
        guard let coordinator else { throw CloudSyncError.notRunning }
        try await coordinator.declineJoinRequest(id)
    }

    func deleteOrLeaveGroup(_ groupID: UUID) async throws {
        guard let coordinator else { throw CloudSyncError.notRunning }
        try await coordinator.deleteOrLeaveGroup(groupID)
    }

    /// Unsigned development builds have no entitlements; CloudKit would trap on first use.
    static var hasCloudKitEntitlement: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String]
        else { return false }
        return value.contains(containerIdentifier)
        #else
        // iOS apps cannot run without a signature; allow opting out for unsigned simulator runs.
        return ProcessInfo.processInfo.environment["TALARENO_DISABLE_SYNC"] == nil
        #endif
    }
}

enum CloudSyncError: LocalizedError {
    case notRunning

    var errorDescription: String? {
        "Dafür muss die iCloud-Synchronisation eingeschaltet sein."
    }
}
