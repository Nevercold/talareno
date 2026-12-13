// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage

/// Invitation links for groups.
///
/// A link is `https://wltr.digital/talareno/join#s=<share URL>&k=<group key>&i=<key id>`:
/// - the CloudKit share (zone-wide, "anyone with the link can join") gives access to the zone,
/// - the group key in the **fragment** decrypts the content. Fragments are never sent to a server –
///   neither to wltr.digital nor to Apple – so Apple only ever stores ciphertext.
/// Whoever has the link can join; people share it only with the group (explained in the UI).
public struct GroupInvitation: Equatable, Sendable {
    public static let baseURL = URL(string: "https://wltr.digital/talareno/join")!

    public let shareURL: URL
    public let keyID: UUID
    public let key: Data

    public init(shareURL: URL, keyID: UUID, key: Data) {
        self.shareURL = shareURL
        self.keyID = keyID
        self.key = key
    }

    public var url: URL {
        var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false)!
        components.fragment = "s=\(Self.base64URL(Data(shareURL.absoluteString.utf8)))&k=\(Self.base64URL(key))&i=\(keyID.uuidString)"
        return components.url!
    }

    /// Parses an invitation link; `nil` for anything that is not a well-formed Talareno invitation.
    public init?(url: URL) {
        guard url.scheme == "https", url.host() == Self.baseURL.host(), url.path().hasPrefix(Self.baseURL.path()),
              let fragment = url.fragment(percentEncoded: false)
        else { return nil }
        var values: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        guard let shareData = values["s"].flatMap(Self.decodeBase64URL),
              let shareText = String(data: shareData, encoding: .utf8),
              let shareURL = URL(string: shareText),
              shareURL.scheme == "https", shareURL.host()?.hasSuffix("icloud.com") == true,
              let key = values["k"].flatMap(Self.decodeBase64URL), key.count == 32,
              let keyID = values["i"].flatMap(UUID.init(uuidString:))
        else { return nil }
        self.init(shareURL: shareURL, keyID: keyID, key: key)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

extension SyncCoordinator {
    /// Creates (or reuses) the zone-wide share of a group this user owns and returns the invitation link.
    public func createInvitation(groupID: UUID) async throws -> URL {
        guard let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }) else {
            throw SyncError.malformedPayload
        }
        guard let key = try keys.load(id: group.keyID) else { throw SyncError.missingKey(group.keyID) }
        let cloud = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: group.zoneName)
        _ = try await cloud.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        try markZoneCreated(group.zoneName)

        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        var share = (try? await cloud.record(for: shareID)) as? CKShare
        if share == nil {
            let new = CKShare(recordZoneID: zoneID)
            // Neutral title: the real group name exists only inside the encrypted payload.
            new[CKShare.SystemFieldKey.title] = "Talareno-Gruppe" as NSString
            new.publicPermission = .readWrite
            let result = try await cloud.modifyRecords(saving: [new], deleting: [])
            share = try result.saveResults[new.recordID]?.get() as? CKShare
        }
        guard let shareURL = share?.url else { throw SyncError.malformedPayload }
        try enqueueLocalChanges()
        return GroupInvitation(shareURL: shareURL, keyID: key.id, key: key.rawRepresentation).url
    }

    /// Joins a group from an invitation link: stores the group key, accepts the CloudKit share and
    /// fetches the group. Returns the group's id.
    public func acceptInvitation(_ invitation: GroupInvitation) async throws -> UUID {
        try keys.save(try ContentKey(id: invitation.keyID, rawRepresentation: invitation.key))
        let metadata = try await container.shareMetadata(for: invitation.shareURL)
        _ = try await container.accept(metadata)
        guard let groupID = Self.groupID(zoneName: metadata.share.recordID.zoneID.zoneName) else { throw SyncError.malformedPayload }
        try await fetchSharedChanges()
        return groupID
    }

    /// The CloudKit user record name of this iCloud account (to mark "this member is me").
    public func currentUserRecordName() async throws -> String {
        try await container.userRecordID().recordName
    }
}
