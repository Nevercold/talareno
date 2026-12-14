// SPDX-License-Identifier: MPL-2.0

import CloudKit
import SwiftUI

/// Receives CloudKit shares the user accepted from Messages, Mail or a link opened by the system
/// (`CKSharingSupported`), and asks the group owner for the key (`SyncCoordinator.acceptShare`).
#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        // Cold start from an invitation: the metadata comes with the connection options.
        if let metadata = options.cloudKitShareMetadata {
            Task { @MainActor in await AppDependencies.model.cloud.acceptShareWhenReady(metadata) }
        }
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Task { @MainActor in await AppDependencies.model.cloud.acceptShareWhenReady(metadata) }
    }
}
#else
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Task { @MainActor in await AppDependencies.model.cloud.acceptShareWhenReady(metadata) }
    }
}
#endif

/// The share-sheet item for inviting people to a group: offers Apple's collaboration flow
/// ("Zusammenarbeiten") in Messages, Mail and AirDrop.
struct GroupShareItem: Transferable {
    let groupID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CKShareTransferRepresentation { item in
            .prepareShare(container: CKContainer(identifier: CloudSync.containerIdentifier), allowedSharingOptions: .standard) {
                try await GroupShareItem.prepare(item.groupID)
            }
        }
    }

    @MainActor
    static func prepare(_ groupID: UUID) async throws -> CKShare {
        do {
            return try await AppDependencies.model.cloud.prepareCollaborationShare(groupID)
        } catch {
            // Messages only keeps spinning on a failure; say what went wrong.
            AppDependencies.model.show("Einladung konnte nicht vorbereitet werden: \(error.localizedDescription)", isError: true)
            throw error
        }
    }
}
