// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import os
import Storage

/// Connects the local database with the user's private CloudKit database via `CKSyncEngine`.
///
/// - Upload: records marked dirty in `syncState` are sent as encrypted payloads (RecordCodec).
/// - Download: incoming records are decrypted and merged per field (HLC, last writer wins).
/// - Conflicts (`serverRecordChanged`) are merged the same way and re-uploaded.
/// - Lost zone / reset iCloud Keychain (`userDidResetEncryptedDataKey`, docs/architecture.md):
///   the zone is recreated and all local data is uploaded again.
///
/// Groups (shared database) follow in phase 5.
public final class SyncCoordinator: CKSyncEngineDelegate, @unchecked Sendable {
    public enum Notice: Sendable, Equatable {
        /// iCloud storage is full – sync paused, local work continues.
        case quotaExceeded
        /// The encryption keys in iCloud were reset; local data is being uploaded again.
        case cloudDataReset
        /// The user signed out of iCloud or switched accounts. The app asks whether to keep or remove local data.
        case accountChanged(signedOut: Bool)
        /// A record was encrypted with a key that has not arrived via iCloud Keychain yet.
        case waitingForKey
        /// Records changed or were deleted by another device – reload the UI.
        case remoteChanges
        case error(String)
    }

    public static let personalZoneName = "Personal"

    let database: AppDatabase
    let keys: any KeyStore
    let container: CKContainer
    let zoneID = CKRecordZone.ID(zoneName: SyncCoordinator.personalZoneName)
    let clock: ClockGenerator
    private let lock = NSLock()
    private var engine: CKSyncEngine?
    /// Uploaded-but-unconfirmed state per record name.
    private var inFlight: [String: (json: Data, clocks: [String: HybridLogicalClock])] = [:]
    /// Temporary encrypted asset files awaiting upload, per record name.
    private var pendingAssetFiles: [String: URL] = [:]
    /// Local receipt files; set by the app so receipts sync with their (encrypted) originals.
    public var receiptFiles: ReceiptFileStore?
    private let log = Logger(subsystem: "digital.wltr.talareno", category: "sync")
    public var onNotice: (@Sendable (Notice) -> Void)?

    public init(database: AppDatabase, keys: any KeyStore, containerIdentifier: String) throws {
        self.database = database
        self.keys = keys
        self.container = CKContainer(identifier: containerIdentifier)

        let node: String
        if let stored = try database.syncMetadata(MetaKey.node).flatMap({ String(data: $0, encoding: .utf8) }) {
            node = stored
        } else {
            node = String(UUID().uuidString.prefix(8))
            try database.setSyncMetadata(MetaKey.node, Data(node.utf8))
        }
        let lastClock = try database.syncMetadata(MetaKey.clock).flatMap { String(data: $0, encoding: .utf8) }.flatMap(HybridLogicalClock.init)
        self.clock = ClockGenerator(node: node, last: lastClock)
    }

    /// Creates the engine and schedules pending work. Call once after launch.
    public func start() throws {
        let serialization = try database.syncMetadata(MetaKey.engineState).flatMap {
            try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let configuration = CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: serialization, delegate: self)
        let engine = CKSyncEngine(configuration)
        lock.withLock { self.engine = engine }

        if try database.syncMetadata(MetaKey.zoneCreated) == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        retryUndecryptable()
        try enqueueLocalChanges()
    }

    /// Call after local writes (the repository marks records dirty; this hands them to the engine).
    public func enqueueLocalChanges() throws {
        guard let engine = lock.withLock({ engine }) else { return }
        let pending = try database.pendingUploads()
        let changes: [CKSyncEngine.PendingRecordZoneChange] = pending.compactMap { item in
            guard let type = SyncedRecordType(rawValue: item.type) else { return nil }
            let recordID = CKRecord.ID(recordName: RecordCodec.recordName(type: type, id: item.id), zoneID: zoneID)
            return item.isDeleted ? .deleteRecord(recordID) : .saveRecord(recordID)
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    #if DEBUG
    /// Development only: creates every record type (and the receipt asset field) in the CloudKit
    /// **Development** schema by saving one dummy record per type into a temporary zone, then deletes
    /// the zone again. Afterwards deploy the schema to Production in the CloudKit Console.
    public func seedDevelopmentSchema() async throws {
        let database = container.privateCloudDatabase
        let zone = CKRecordZone(zoneName: "SchemaSeed")
        _ = try await database.modifyRecordZones(saving: [zone], deleting: [])
        let asset = FileManager.default.temporaryDirectory.appending(path: "schema-seed.bin")
        try Data([0]).write(to: asset)
        let records = SyncedRecordType.allCases.map { type in
            let record = CKRecord(recordType: type.rawValue, recordID: CKRecord.ID(recordName: "seed-\(type.rawValue)", zoneID: zone.zoneID))
            record.encryptedValues[RecordCodec.payloadKey] = Data([0])
            record[RecordCodec.versionKey] = RecordCodec.schemaVersion as NSNumber
            if type == .receipt { record[ReceiptAssets.assetField] = CKAsset(fileURL: asset) }
            return record
        }
        let result = try await database.modifyRecords(saving: records, deleting: [])
        for (id, outcome) in result.saveResults {
            if case let .failure(error) = outcome { log.error("Seeding \(id.recordName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
        }
        _ = try await database.modifyRecordZones(saving: [], deleting: [zone.zoneID])
        try? FileManager.default.removeItem(at: asset)
    }
    #endif

    /// Manual "pull to refresh".
    public func syncNow() async throws {
        guard let engine = lock.withLock({ engine }) else { return }
        try await engine.fetchChanges()
        try await engine.sendChanges()
    }

    // MARK: CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        do {
            switch event {
            case let .stateUpdate(update):
                try database.setSyncMetadata(MetaKey.engineState, JSONEncoder().encode(update.stateSerialization))

            case let .accountChange(change):
                try handleAccountChange(change, engine: syncEngine)

            case let .fetchedDatabaseChanges(changes):
                for deletion in changes.deletions where deletion.zoneID == zoneID {
                    try recreateZone(engine: syncEngine, reset: deletion.reason == .encryptedDataReset)
                }

            case let .fetchedRecordZoneChanges(changes):
                for modification in changes.modifications {
                    applyIncoming(modification.record, engine: syncEngine)
                }
                for deletion in changes.deletions {
                    guard let (type, id) = try? RecordCodec.parse(recordName: deletion.recordID.recordName) else { continue }
                    try database.applyRemoteDeletion(type: type, id: id)
                }
                if !changes.modifications.isEmpty || !changes.deletions.isEmpty {
                    onNotice?(.remoteChanges)
                }

            case let .sentDatabaseChanges(sent):
                if sent.savedZones.contains(where: { $0.zoneID == zoneID }) {
                    try database.setSyncMetadata(MetaKey.zoneCreated, Data([1]))
                }
                for failure in sent.failedZoneSaves {
                    log.error("Zone save failed: \(failure.error.localizedDescription, privacy: .public)")
                }

            case let .sentRecordZoneChanges(sent):
                try handleSent(sent, engine: syncEngine)

            default:
                break
            }
        } catch {
            log.error("Sync event failed: \(String(describing: error), privacy: .public)")
            onNotice?(.error(String(describing: error)))
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            self.outgoingRecord(for: recordID, engine: syncEngine)
        }
    }

    // MARK: Upload

    private func outgoingRecord(for recordID: CKRecord.ID, engine: CKSyncEngine) -> CKRecord? {
        do {
            let (type, id) = try RecordCodec.parse(recordName: recordID.recordName)
            guard let json = try database.recordJSON(type: type, id: id) else {
                // Deleted locally after it was queued – nothing to save.
                engine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            let state = try database.syncState(type: type, id: id)
            let fields = try JSONValue.object(fromJSON: json)
            let lastSynced = try state?.lastSyncedFields.map(JSONValue.object(fromJSON:))
            let previousClocks = try decodeClockColumn(state?.fieldClocks)
            let clocks = FieldMerge.clocksForUpload(current: fields, lastSynced: lastSynced, previousClocks: previousClocks, tick: clock.tick)
            try persistClock()

            var payloadFields = fields
            var assetURL: URL?
            if type == .receipt, let receiptFiles {
                assetURL = try ReceiptAssets.prepareUpload(id: id, fields: &payloadFields, lastSynced: lastSynced, files: receiptFiles)
            }
            let payload = RecordPayload(fields: payloadFields, clocks: FieldMerge.encodeClocks(clocks))
            let record = try RecordCodec.makeRecord(type: type, id: id, zoneID: recordID.zoneID, payload: payload, key: try personalKey(), systemFields: state?.systemFields)
            if let assetURL {
                record[ReceiptAssets.assetField] = CKAsset(fileURL: assetURL)
            }
            lock.withLock {
                inFlight[recordID.recordName] = (json, clocks)
                if let assetURL { pendingAssetFiles[recordID.recordName] = assetURL }
            }
            return record
        } catch {
            log.error("Building record failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) throws {
        for record in sent.savedRecords {
            guard let (type, id) = try? RecordCodec.parse(recordName: record.recordID.recordName) else { continue }
            let uploaded = lock.withLock { inFlight.removeValue(forKey: record.recordID.recordName) }
            removeAssetFile(for: record.recordID.recordName)
            let state = SyncState(
                systemFields: RecordCodec.archiveSystemFields(of: record),
                lastSyncedFields: uploaded?.json,
                fieldClocks: try uploaded.map { try encodeClockColumn($0.clocks) },
                needsUpload: false,
                isDeleted: false
            )
            try database.markSynced(type: type, id: id, state: state, uploadedJSON: uploaded?.json)
            if try database.syncState(type: type, id: id)?.needsUpload == true {
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
            }
        }

        for failure in sent.failedRecordSaves {
            let recordID = failure.record.recordID
            let local = lock.withLock { inFlight.removeValue(forKey: recordID.recordName) }
            removeAssetFile(for: recordID.recordName)
            switch failure.error.code {
            case .serverRecordChanged:
                if let serverRecord = failure.error.serverRecord {
                    try mergeConflict(server: serverRecord, local: local, engine: engine)
                }
            case .zoneNotFound, .userDeletedZone:
                let reset = (failure.error.userInfo[CKErrorUserDidResetEncryptedDataKey] as? Bool) == true
                try recreateZone(engine: engine, reset: reset)
            case .unknownItem:
                // Server no longer has it (e.g. purged) – upload as new.
                if let (type, id) = try? RecordCodec.parse(recordName: recordID.recordName), var state = try database.syncState(type: type, id: id) {
                    state.systemFields = nil
                    state.needsUpload = true
                    try database.markSynced(type: type, id: id, state: state, uploadedJSON: nil)
                }
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
            case .quotaExceeded:
                onNotice?(.quotaExceeded)
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
            default:
                log.error("Save failed: \(failure.error.localizedDescription, privacy: .public)")
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
            }
        }

        for recordID in sent.deletedRecordIDs {
            if let (type, id) = try? RecordCodec.parse(recordName: recordID.recordName) {
                try database.forgetSyncState(type: type, id: id)
            }
        }
        for (recordID, error) in sent.failedRecordDeletes {
            if error.code == .unknownItem, let (type, id) = try? RecordCodec.parse(recordName: recordID.recordName) {
                try database.forgetSyncState(type: type, id: id)
            } else {
                engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
            }
        }
    }

    // MARK: Download & merge

    private func applyIncoming(_ record: CKRecord, engine: CKSyncEngine) {
        do {
            let (type, id, payload) = try RecordCodec.readPayload(from: record, keys: keys)
            adoptPersonalKeyIfNeeded(from: record)
            let remoteClocks = FieldMerge.decodeClocks(payload.clocks)
            remoteClocks.values.forEach(clock.observe)

            let state = try database.syncState(type: type, id: id)
            var fields = payload.fields
            var clocks = remoteClocks
            var needsUpload = false

            if state?.needsUpload == true, let localJSON = try database.recordJSON(type: type, id: id) {
                let local = try JSONValue.object(fromJSON: localJSON)
                let lastSynced = try state?.lastSyncedFields.map(JSONValue.object(fromJSON:))
                let localClocks = FieldMerge.clocksForUpload(current: local, lastSynced: lastSynced, previousClocks: try decodeClockColumn(state?.fieldClocks), tick: clock.tick)
                (fields, clocks) = FieldMerge.merge(local: local, localClocks: localClocks, remote: payload.fields, remoteClocks: remoteClocks, now: Date())
                needsUpload = fields != payload.fields
            }

            if type == .receipt, let receiptFiles {
                do {
                    try ReceiptAssets.storeDownloaded(record: record, id: id, fields: payload.fields, files: receiptFiles)
                } catch {
                    log.error("Receipt file could not be stored: \(String(describing: error), privacy: .public)")
                }
            }
            try database.applyRemote(type: type, json: JSONValue.json(fromObject: fields), state: SyncState(
                systemFields: RecordCodec.archiveSystemFields(of: record),
                lastSyncedFields: try JSONValue.json(fromObject: payload.fields),
                fieldClocks: try encodeClockColumn(clocks),
                needsUpload: needsUpload,
                isDeleted: false
            ))
            try persistClock()
            if needsUpload { engine.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)]) }
        } catch SyncError.missingKey {
            // Key not yet synced through iCloud Keychain: keep the record and retry later.
            rememberUndecryptable(record)
            onNotice?(.waitingForKey)
        } catch {
            log.error("Applying incoming record failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func mergeConflict(server: CKRecord, local: (json: Data, clocks: [String: HybridLogicalClock])?, engine: CKSyncEngine) throws {
        let (type, id, payload) = try RecordCodec.readPayload(from: server, keys: keys)
        let remoteClocks = FieldMerge.decodeClocks(payload.clocks)
        remoteClocks.values.forEach(clock.observe)
        guard let local else {
            applyIncoming(server, engine: engine)
            return
        }
        let localFields = try JSONValue.object(fromJSON: local.json)
        let merged = FieldMerge.merge(local: localFields, localClocks: local.clocks, remote: payload.fields, remoteClocks: remoteClocks, now: Date())
        let needsUpload = merged.fields != payload.fields
        try database.applyRemote(type: type, json: JSONValue.json(fromObject: merged.fields), state: SyncState(
            systemFields: RecordCodec.archiveSystemFields(of: server),
            lastSyncedFields: try JSONValue.json(fromObject: payload.fields),
            fieldClocks: try encodeClockColumn(merged.clocks),
            needsUpload: needsUpload,
            isDeleted: false
        ))
        if needsUpload { engine.state.add(pendingRecordZoneChanges: [.saveRecord(server.recordID)]) }
    }

    // MARK: Account and zone lifecycle

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange, engine: CKSyncEngine) throws {
        switch change.changeType {
        case .signIn:
            try database.markAllForUpload()
            try enqueueLocalChanges()
        case .signOut:
            try resetEngineState()
            onNotice?(.accountChanged(signedOut: true))
        case .switchAccounts:
            try resetEngineState()
            onNotice?(.accountChanged(signedOut: false))
        @unknown default:
            break
        }
    }

    private func recreateZone(engine: CKSyncEngine, reset: Bool) throws {
        try database.setSyncMetadata(MetaKey.zoneCreated, nil)
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        try database.markAllForUpload()
        try enqueueLocalChanges()
        if reset { onNotice?(.cloudDataReset) }
    }

    private func resetEngineState() throws {
        try database.setSyncMetadata(MetaKey.engineState, nil)
        try database.setSyncMetadata(MetaKey.zoneCreated, nil)
    }

    // MARK: Keys

    /// The content key of the personal zone; created on first upload, shared via iCloud Keychain.
    private func personalKey() throws -> ContentKey {
        if let idData = try database.syncMetadata(MetaKey.personalKeyID),
           let id = UUID(uuidString: String(decoding: idData, as: UTF8.self)),
           let key = try keys.load(id: id) {
            return key
        }
        let key = ContentKey()
        try keys.save(key)
        try database.setSyncMetadata(MetaKey.personalKeyID, Data(key.id.uuidString.utf8))
        return key
    }

    /// A second device adopts the key it finds on existing records instead of creating its own.
    private func adoptPersonalKeyIfNeeded(from record: CKRecord) {
        guard record.recordID.zoneID == zoneID,
              (try? database.syncMetadata(MetaKey.personalKeyID)) == nil,
              let sealed = record.encryptedValues[RecordCodec.payloadKey] as? Data,
              let keyID = try? PayloadCipher.keyID(of: sealed)
        else { return }
        try? database.setSyncMetadata(MetaKey.personalKeyID, Data(keyID.uuidString.utf8))
    }

    private func rememberUndecryptable(_ record: CKRecord) {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encode(with: archiver)
        archiver.finishEncoding()
        var list = (try? database.syncMetadata(MetaKey.undecryptable)).flatMap { try? JSONDecoder().decode([Data].self, from: $0) } ?? []
        list.append(archiver.encodedData)
        try? database.setSyncMetadata(MetaKey.undecryptable, try? JSONEncoder().encode(list))
    }

    private func retryUndecryptable() {
        guard let engine = lock.withLock({ engine }),
              let data = try? database.syncMetadata(MetaKey.undecryptable),
              let list = try? JSONDecoder().decode([Data].self, from: data)
        else { return }
        try? database.setSyncMetadata(MetaKey.undecryptable, nil)
        for archived in list {
            if let record = RecordCodec.unarchive(archived) { applyIncoming(record, engine: engine) }
        }
    }

    // MARK: Helpers

    private func removeAssetFile(for recordName: String) {
        if let url = lock.withLock({ pendingAssetFiles.removeValue(forKey: recordName) }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private enum MetaKey {
        static let engineState = "engineState"
        static let zoneCreated = "zoneCreated.Personal"
        static let personalKeyID = "personalKeyID"
        static let node = "clockNode"
        static let clock = "clock"
        static let undecryptable = "undecryptable"
    }

    private func persistClock() throws {
        try database.setSyncMetadata(MetaKey.clock, Data(clock.current.description.utf8))
    }

    private func decodeClockColumn(_ data: Data?) throws -> [String: HybridLogicalClock] {
        guard let data else { return [:] }
        return FieldMerge.decodeClocks(try JSONDecoder().decode([String: String].self, from: data))
    }

    private func encodeClockColumn(_ clocks: [String: HybridLogicalClock]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(FieldMerge.encodeClocks(clocks))
    }
}
