// SPDX-License-Identifier: MPL-2.0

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
    static let containerIdentifier = "iCloud.digital.wltr.talareno"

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
        }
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
