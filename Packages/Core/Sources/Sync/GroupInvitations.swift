// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage

/// Invitation links for groups.
///
/// A link is `https://wltr.digital/talareno/join#s=<share URL>&k=<group key>&i=<key id>&o=<owner key>`:
/// - the CloudKit share (zone-wide, "anyone with the link can join") gives access to the zone,
/// - the group key in the **fragment** decrypts the content. Fragments are never sent to a server –
///   neither to wltr.digital nor to Apple – so Apple only ever stores ciphertext,
/// - the owner's signing key is pinned: only the owner can rotate the group key later.
/// Whoever has the link can join; people share it only with the group (explained in the UI).
public struct GroupInvitation: Equatable, Sendable {
    public static let baseURL = URL(string: "https://wltr.digital/talareno/join")!

    public let shareURL: URL
    public let keyID: UUID
    public let key: Data
    public let ownerKey: Data

    public init(shareURL: URL, keyID: UUID, key: Data, ownerKey: Data) {
        self.shareURL = shareURL
        self.keyID = keyID
        self.key = key
        self.ownerKey = ownerKey
    }

    public var url: URL {
        var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false)!
        components.fragment = "s=\(Self.base64URL(Data(shareURL.absoluteString.utf8)))&k=\(Self.base64URL(key))&i=\(keyID.uuidString)&o=\(Self.base64URL(ownerKey))"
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
              let keyID = values["i"].flatMap(UUID.init(uuidString:)),
              let ownerKey = values["o"].flatMap(Self.decodeBase64URL), ownerKey.count == 32
        else { return nil }
        self.init(shareURL: shareURL, keyID: keyID, key: key, ownerKey: ownerKey)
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
        let identity = try MemberIdentity.loadOrCreate(in: keys)
        return GroupInvitation(shareURL: shareURL, keyID: key.id, key: key.rawRepresentation, ownerKey: identity.signingPublicKey).url
    }

    /// Joins a group from an invitation link: stores the group key, accepts the CloudKit share and
    /// fetches the group. Returns the group's id.
    public func acceptInvitation(_ invitation: GroupInvitation) async throws -> UUID {
        try keys.save(try ContentKey(id: invitation.keyID, rawRepresentation: invitation.key))
        let metadata = try await container.shareMetadata(for: invitation.shareURL)
        guard let groupID = Self.groupID(zoneName: metadata.share.recordID.zoneID.zoneName) else { throw SyncError.malformedPayload }
        // Pin the owner before the first record arrives.
        try database.setSyncMetadata("groupOwnerKey." + groupID.uuidString, invitation.ownerKey)
        _ = try await container.accept(metadata)
        try await fetchSharedChanges()
        return groupID
    }

    /// Replaces the key of a group this user owns, e.g. after removing a member: the new key is sealed
    /// to every remaining member's identity, the rotation is signed, all records of the group are
    /// re-encrypted, the old invitation link stops working and the removed member loses access to the
    /// CloudKit zone.
    public func rotateGroupKey(groupID: UUID, removing memberID: UUID?) async throws {
        guard let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }),
              try database.groupLocal(groupID)?.isOwner == true
        else { throw SyncError.malformedPayload }
        let identity = try MemberIdentity.loadOrCreate(in: keys)
        var removed: GroupMember?
        if let memberID, var member = try database.members(of: groupID, includeRemoved: true).first(where: { $0.id == memberID }) {
            member.isRemoved = true
            try database.save(member)
            removed = member
        }
        let newKey = ContentKey()
        try keys.save(newKey)
        let context = Self.envelopeContext(groupID: groupID, keyID: newKey.id)
        let recipients = Set(try database.members(of: groupID).compactMap(\.publicKey) + [identity.publicKey])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let envelopes = try recipients.sorted { $0.lexicographicallyPrecedes($1) }.map {
            try encoder.encode(KeyEnvelope.seal(newKey, to: $0, context: context))
        }
        let content = GroupKeyRecord.Content(groupID: groupID, keyID: newKey.id, previousKeyID: group.keyID, envelopes: envelopes)
        let contentData = try encoder.encode(content)
        try database.rotateGroupKey(GroupKeyRecord(content: content, contentData: contentData, signature: try identity.sign(contentData)))
        try enqueueLocalChanges()
        if let recordName = removed?.userRecordName {
            try await removeShareParticipant(recordName: recordName, zoneName: group.zoneName)
        }
    }

    func removeShareParticipant(recordName: String, zoneName: String) async throws {
        let cloud = container.privateCloudDatabase
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: CKRecordZone.ID(zoneName: zoneName))
        guard let share = try await cloud.record(for: shareID) as? CKShare else { return }
        let matching = share.participants.filter { $0.userIdentity.userRecordID?.recordName == recordName && $0.role != .owner }
        guard !matching.isEmpty else { return }
        matching.forEach(share.removeParticipant)
        _ = try await cloud.modifyRecords(saving: [share], deleting: [])
    }

    /// Deletes a group this user owns everywhere (the zone and with it the share), or leaves a joined
    /// group (removes this user from the share). Local data is removed in both cases.
    public func deleteOrLeaveGroup(_ groupID: UUID) async throws {
        guard let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }) else { return }
        let local = try database.groupLocal(groupID)
        try database.removeGroupLocally(groupID)
        if let owner = local?.zoneOwnerName, owner != CKCurrentUserDefaultName {
            let zoneID = CKRecordZone.ID(zoneName: group.zoneName, ownerName: owner)
            _ = try? await container.sharedCloudDatabase.modifyRecordZones(saving: [], deleting: [zoneID])
        } else {
            _ = try? await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [CKRecordZone.ID(zoneName: group.zoneName)])
        }
    }

    /// The CloudKit user record name of this iCloud account (to mark "this member is me").
    public func currentUserRecordName() async throws -> String {
        try await container.userRecordID().recordName
    }
}
