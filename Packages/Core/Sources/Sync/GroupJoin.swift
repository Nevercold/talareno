// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage

/// Joining a group through Apple's collaboration flow (Messages, Mail, AirDrop …).
///
/// The system delivers only the CloudKit share – not our group key. So the key is handed over by
/// the owner instead:
/// 1. The owner's share zone contains `JoinInfo`: the owner's public identity keys.
/// 2. Whoever accepts the share writes a `GroupJoinRequest`: their name and public key, sealed to the
///    owner. Both devices show the same safety code derived from that public key.
/// 3. The owner confirms (or declines). Confirming writes a `GroupJoinGrant`: the current group key
///    sealed to the requester's key and signed by the owner.
/// Apple only relays: without the owner's confirmation nobody receives the key.
public struct PendingJoin: Codable, Hashable, Sendable {
    public let groupID: UUID
    public let requestID: UUID
    public let name: String
    public let safetyCode: String
}

extension SyncCoordinator {
    static let joinInfoType = "GroupJoinInfo"
    static let joinRequestType = "GroupJoinRequest"
    static let joinGrantType = "GroupJoinGrant"
    static let joinRecordTypes: Set<String> = [joinInfoType, joinRequestType, joinGrantType]
    private static let pendingJoinsKey = "pendingJoins"

    private struct JoinInfo: Codable { let agreementKey: Data; let signingKey: Data }
    private struct RequestBody: Codable { let name: String; let publicKey: Data }
    private struct GrantContent: Codable { let requestID: UUID; let groupID: UUID; let keyID: UUID; let envelope: Data }
    private struct Grant: Codable { let content: Data; let signature: Data }

    static func joinContext(groupID: UUID, requestID: UUID) -> Data {
        Data("join/\(groupID.uuidString)/\(requestID.uuidString)".utf8)
    }

    // MARK: Owner

    /// The zone-wide share of a group this user owns, created if needed, plus the `JoinInfo` record.
    /// Hand it to the system share sheet (`CKShareTransferRepresentation`).
    public func prepareCollaborationShare(groupID: UUID) async throws -> CKShare {
        guard let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }),
              try database.groupLocal(groupID)?.isOwner == true
        else { throw SyncError.malformedPayload }
        let cloud = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: group.zoneName)
        _ = try await cloud.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        try markZoneCreated(group.zoneName)

        let identity = try MemberIdentity.loadOrCreate(in: keys)
        let info = CKRecord(recordType: Self.joinInfoType, recordID: CKRecord.ID(recordName: "JoinInfo", zoneID: zoneID))
        info.encryptedValues[RecordCodec.payloadKey] = try JSONEncoder().encode(JoinInfo(agreementKey: identity.publicKey, signingKey: identity.signingPublicKey))
        info[RecordCodec.versionKey] = RecordCodec.schemaVersion as NSNumber

        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        let existing = (try? await cloud.record(for: shareID)) as? CKShare
        let share = existing ?? CKShare(recordZoneID: zoneID)
        if existing == nil {
            share[CKShare.SystemFieldKey.title] = "Talareno-Gruppe" as NSString
        }
        let result = try await cloud.modifyRecords(saving: existing == nil ? [share, info] : [info], deleting: [], savePolicy: .allKeys)
        try enqueueLocalChanges()
        if existing == nil, let saved = try result.saveResults[share.recordID]?.get() as? CKShare { return saved }
        return share
    }

    /// Hands the group key to a confirmed requester.
    public func approveJoinRequest(_ id: UUID) async throws {
        guard let request = try database.joinRequest(id),
              let group = try database.groups(includeArchived: true).first(where: { $0.id == request.groupID }),
              try database.groupLocal(group.id)?.isOwner == true,
              let key = try keys.load(id: group.keyID)
        else { throw SyncError.malformedPayload }
        let identity = try MemberIdentity.loadOrCreate(in: keys)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let envelope = try KeyEnvelope.seal(key, to: request.publicKey, context: Self.envelopeContext(groupID: group.id, keyID: key.id))
        let content = try encoder.encode(GrantContent(requestID: id, groupID: group.id, keyID: key.id, envelope: encoder.encode(envelope)))
        let zoneID = CKRecordZone.ID(zoneName: group.zoneName)
        let grant = CKRecord(recordType: Self.joinGrantType, recordID: CKRecord.ID(recordName: "Grant.\(id.uuidString)", zoneID: zoneID))
        grant.encryptedValues[RecordCodec.payloadKey] = try encoder.encode(Grant(content: content, signature: identity.sign(content)))
        grant[RecordCodec.versionKey] = RecordCodec.schemaVersion as NSNumber
        _ = try await container.privateCloudDatabase.modifyRecords(
            saving: [grant], deleting: [CKRecord.ID(recordName: "Request.\(id.uuidString)", zoneID: zoneID)]
        )
        try database.deleteJoinRequest(id)
    }

    /// Declines a request and removes the person from the share.
    public func declineJoinRequest(_ id: UUID) async throws {
        guard let request = try database.joinRequest(id),
              let group = try database.groups(includeArchived: true).first(where: { $0.id == request.groupID })
        else { return }
        let zoneID = CKRecordZone.ID(zoneName: group.zoneName)
        _ = try? await container.privateCloudDatabase.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: "Request.\(id.uuidString)", zoneID: zoneID)])
        if let creator = request.creatorRecordName {
            try? await removeShareParticipant(recordName: creator, zoneName: group.zoneName)
        }
        try database.deleteJoinRequest(id)
    }

    // MARK: Requester

    /// Accepts a share the system handed to the app (tap on a Messages invitation) and asks the owner
    /// for the key. Returns the group id; the group appears once the owner confirmed.
    @discardableResult
    public func acceptShare(_ metadata: CKShare.Metadata, displayName: String) async throws -> UUID {
        let zoneID = metadata.share.recordID.zoneID
        guard let groupID = Self.groupID(zoneName: zoneID.zoneName) else { throw SyncError.malformedPayload }
        _ = try await container.accept(metadata)
        if let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }), try keys.load(id: group.keyID) != nil {
            try await fetchSharedChanges() // already a member (e.g. invited again)
            return groupID
        }
        let shared = container.sharedCloudDatabase
        guard let infoRecord = try? await shared.record(for: CKRecord.ID(recordName: "JoinInfo", zoneID: zoneID)),
              let infoData = infoRecord.encryptedValues[RecordCodec.payloadKey] as? Data,
              let info = try? JSONDecoder().decode(JoinInfo.self, from: infoData)
        else { throw SyncError.malformedPayload }
        let pinKey = "groupOwnerKey." + groupID.uuidString
        if try database.syncMetadata(pinKey) == nil { try database.setSyncMetadata(pinKey, info.signingKey) }

        let identity = try MemberIdentity.loadOrCreate(in: keys)
        let requestID = UUID()
        let name = displayName.isEmpty ? "Neues Mitglied" : displayName
        let body = try JSONEncoder().encode(RequestBody(name: name, publicKey: identity.publicKey))
        let request = CKRecord(recordType: Self.joinRequestType, recordID: CKRecord.ID(recordName: "Request.\(requestID.uuidString)", zoneID: zoneID))
        request.encryptedValues[RecordCodec.payloadKey] = try PublicKeySeal.seal(body, to: info.agreementKey, context: Self.joinContext(groupID: groupID, requestID: requestID))
        request[RecordCodec.versionKey] = RecordCodec.schemaVersion as NSNumber
        _ = try await shared.modifyRecords(saving: [request], deleting: [])

        var pending = pendingJoins()
        pending.removeAll { $0.groupID == groupID }
        pending.append(PendingJoin(groupID: groupID, requestID: requestID, name: name, safetyCode: SafetyCode.code(for: identity.publicKey)))
        try database.setSyncMetadata(Self.pendingJoinsKey, JSONEncoder().encode(pending))
        try await fetchSharedChanges()
        return groupID
    }

    /// Groups this user asked to join and that are waiting for the owner.
    public func pendingJoins() -> [PendingJoin] {
        (try? database.syncMetadata(Self.pendingJoinsKey)).flatMap { try? JSONDecoder().decode([PendingJoin].self, from: $0) } ?? []
    }

    // MARK: Incoming join records

    /// Requests arrive in zones this user owns (private database); grants in joined zones (shared).
    func handleJoinRecord(_ record: CKRecord, shared: Bool) {
        do {
            switch record.recordType {
            case Self.joinRequestType where !shared:
                try handleJoinRequest(record)
            case Self.joinGrantType where shared:
                try handleJoinGrant(record)
            default:
                break // JoinInfo, or a record in the wrong database
            }
        } catch {
            log.error("Join record failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func handleJoinRequest(_ record: CKRecord) throws {
        let zone = record.recordID.zoneID
        guard zone.ownerName == CKCurrentUserDefaultName,
              let groupID = Self.groupID(zoneName: zone.zoneName),
              let group = try database.groups(includeArchived: true).first(where: { $0.id == groupID }),
              record.recordID.recordName.hasPrefix("Request."),
              let requestID = UUID(uuidString: String(record.recordID.recordName.dropFirst("Request.".count))),
              try database.joinRequest(requestID) == nil,
              let sealed = record.encryptedValues[RecordCodec.payloadKey] as? Data
        else { return }
        let identity = try MemberIdentity.loadOrCreate(in: keys)
        let body = try JSONDecoder().decode(RequestBody.self, from: PublicKeySeal.open(sealed, with: identity, context: Self.joinContext(groupID: groupID, requestID: requestID)))
        guard body.publicKey.count == 32 else { return }
        let name = String(body.name.prefix(60))
        try database.save(GroupJoinRequest(id: requestID, groupID: groupID, name: name, publicKey: body.publicKey,
                                           creatorRecordName: record.creatorUserRecordID?.recordName))
        onNotice?(.joinRequest(group: group.name, name: name))
    }

    private func handleJoinGrant(_ record: CKRecord) throws {
        let zone = record.recordID.zoneID
        guard let groupID = Self.groupID(zoneName: zone.zoneName),
              let pending = pendingJoins().first(where: { $0.groupID == groupID }),
              record.recordID.recordName == "Grant.\(pending.requestID.uuidString)",
              let data = record.encryptedValues[RecordCodec.payloadKey] as? Data,
              let signer = try database.syncMetadata("groupOwnerKey." + groupID.uuidString)
        else { return }
        let grant = try JSONDecoder().decode(Grant.self, from: data)
        guard MemberIdentity.verify(grant.signature, of: grant.content, signer: signer) else {
            log.error("Ignored a join grant without a valid owner signature")
            return
        }
        let content = try JSONDecoder().decode(GrantContent.self, from: grant.content)
        guard content.groupID == groupID, content.requestID == pending.requestID else { return }
        let identity = try MemberIdentity.loadOrCreate(in: keys)
        let envelope = try JSONDecoder().decode(KeyEnvelope.self, from: content.envelope)
        let key = try envelope.open(with: identity, context: Self.envelopeContext(groupID: groupID, keyID: content.keyID))
        guard key.id == content.keyID else { return }
        try keys.save(key)

        let remaining = pendingJoins().filter { $0.groupID != groupID }
        try database.setSyncMetadata(Self.pendingJoinsKey, JSONEncoder().encode(remaining))
        retryUndecryptable()
        onNotice?(.joinedGroup(groupID: groupID, myName: pending.name))
        let shared = container.sharedCloudDatabase
        Task { _ = try? await shared.modifyRecords(saving: [], deleting: [record.recordID]) }
    }
}
