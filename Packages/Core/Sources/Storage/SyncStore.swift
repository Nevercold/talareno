// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB

/// Record types that are synced. The raw value is the CloudKit record type.
public enum SyncedRecordType: String, CaseIterable, Sendable {
    case account = "Account"
    case transaction = "Transaction"
    case category = "TransactionCategory"
    case budget = "Budget"
    case receipt = "Receipt"
    case savingsGoal = "SavingsGoal"
    case group = "Group"
    case groupMember = "GroupMember"
    case groupExpense = "GroupExpense"
    case groupSettlement = "GroupSettlement"

    /// Group-scoped records live in the group's shared zone, encrypted with the group key.
    public var isGroupScoped: Bool {
        switch self {
        case .group, .groupMember, .groupExpense, .groupSettlement: true
        default: false
        }
    }
}

/// Local sync bookkeeping for one record.
public struct SyncState: Sendable, Equatable {
    public var systemFields: Data?
    /// Field values as last confirmed by the server (JSON object), to detect local field changes.
    public var lastSyncedFields: Data?
    /// JSON object field → clock string.
    public var fieldClocks: Data?
    public var needsUpload: Bool
    public var isDeleted: Bool

    public init(systemFields: Data?, lastSyncedFields: Data?, fieldClocks: Data?, needsUpload: Bool, isDeleted: Bool) {
        self.systemFields = systemFields
        self.lastSyncedFields = lastSyncedFields
        self.fieldClocks = fieldClocks
        self.needsUpload = needsUpload
        self.isDeleted = isDeleted
    }
}

/// Storage API used by the Sync module. Works on JSON representations so Sync stays generic
/// over record types and never needs to know the schema.
extension AppDatabase {
    static let syncEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    static let syncDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    /// Current local record as JSON object, or `nil` if it does not exist (deleted).
    public func recordJSON(type: SyncedRecordType, id: UUID) throws -> Data? {
        try writer.read { db in
            switch type {
            case .account: try Account.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .transaction: try TransactionRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .category: try TransactionCategory.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .budget: try Budget.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .receipt: try ReceiptRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .savingsGoal: try SavingsGoal.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .group: try GroupRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupMember: try GroupMember.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupExpense: try GroupExpense.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupSettlement: try GroupSettlement.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            }
        }
    }

    /// Writes a record that came from the server. Does not mark it for upload.
    public func applyRemote(type: SyncedRecordType, json: Data, state: SyncState) throws {
        try writer.write { db in
            switch type {
            case .account: try Self.syncDecoder.decode(Account.self, from: json).save(db)
            case .transaction: try Self.syncDecoder.decode(TransactionRecord.self, from: json).save(db)
            case .category: try Self.syncDecoder.decode(TransactionCategory.self, from: json).save(db)
            case .budget: try Self.syncDecoder.decode(Budget.self, from: json).save(db)
            case .receipt: try Self.syncDecoder.decode(ReceiptRecord.self, from: json).save(db)
            case .savingsGoal: try Self.syncDecoder.decode(SavingsGoal.self, from: json).save(db)
            case .group: try Self.syncDecoder.decode(GroupRecord.self, from: json).save(db)
            case .groupMember: try Self.syncDecoder.decode(GroupMember.self, from: json).save(db)
            case .groupExpense: try Self.syncDecoder.decode(GroupExpense.self, from: json).save(db)
            case .groupSettlement: try Self.syncDecoder.decode(GroupSettlement.self, from: json).save(db)
            }
            let id = try Self.syncDecoder.decode(IDOnly.self, from: json).id
            try Self.writeState(db, type: type, id: id, state: state)
        }
    }

    /// Deletes a record because the server deleted it. Does not mark it for upload.
    public func applyRemoteDeletion(type: SyncedRecordType, id: UUID) throws {
        try writer.write { db in
            switch type {
            case .account: _ = try Account.deleteOne(db, key: id)
            case .transaction: _ = try TransactionRecord.deleteOne(db, key: id)
            case .category: _ = try TransactionCategory.deleteOne(db, key: id)
            case .budget: _ = try Budget.deleteOne(db, key: id)
            case .receipt: _ = try ReceiptRecord.deleteOne(db, key: id)
            case .savingsGoal: _ = try SavingsGoal.deleteOne(db, key: id)
            case .group: _ = try GroupRecord.deleteOne(db, key: id)
            case .groupMember: _ = try GroupMember.deleteOne(db, key: id)
            case .groupExpense: _ = try GroupExpense.deleteOne(db, key: id)
            case .groupSettlement: _ = try GroupSettlement.deleteOne(db, key: id)
            }
            try db.execute(sql: "DELETE FROM syncState WHERE recordType = ? AND recordID = ?", arguments: [type.rawValue, id])
        }
    }

    public func syncState(type: SyncedRecordType, id: UUID) throws -> SyncState? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM syncState WHERE recordType = ? AND recordID = ?", arguments: [type.rawValue, id]).map {
                SyncState(systemFields: $0["systemFields"], lastSyncedFields: $0["lastSyncedFields"], fieldClocks: $0["fieldClocks"], needsUpload: $0["needsUpload"], isDeleted: $0["isDeleted"])
            }
        }
    }

    /// Stores the server-confirmed state after a successful upload or fetch.
    /// `needsUpload` stays set if the record changed locally in the meantime.
    public func markSynced(type: SyncedRecordType, id: UUID, state: SyncState, uploadedJSON: Data?) throws {
        try writer.write { db in
            var state = state
            if let uploadedJSON {
                let current: Data? = switch type {
                case .account: try Account.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
                case .transaction: try TransactionRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
                case .category: try TransactionCategory.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .budget: try Budget.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .receipt: try ReceiptRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .savingsGoal: try SavingsGoal.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .group: try GroupRecord.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupMember: try GroupMember.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupExpense: try GroupExpense.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
            case .groupSettlement: try GroupSettlement.fetchOne(db, key: id).map { try Self.syncEncoder.encode($0) }
                }
                state.needsUpload = current != uploadedJSON && current != nil
            }
            try Self.writeState(db, type: type, id: id, state: state)
        }
    }

    /// Forgets the server state of a record that was deleted remotely after a local delete.
    public func forgetSyncState(type: SyncedRecordType, id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM syncState WHERE recordType = ? AND recordID = ?", arguments: [type.rawValue, id])
        }
    }

    /// After a zone was lost (e.g. iCloud Keychain reset): everything must be uploaded again.
    public func markAllForUpload() throws {
        try writer.write { db in
            for type in SyncedRecordType.allCases {
                let table = switch type {
                case .account: Account.databaseTableName
                case .transaction: TransactionRecord.databaseTableName
                case .category: TransactionCategory.databaseTableName
                case .budget: Budget.databaseTableName
                case .receipt: ReceiptRecord.databaseTableName
                case .savingsGoal: SavingsGoal.databaseTableName
                case .group: GroupRecord.databaseTableName
                case .groupMember: GroupMember.databaseTableName
                case .groupExpense: GroupExpense.databaseTableName
                case .groupSettlement: GroupSettlement.databaseTableName
                }
                try db.execute(sql: """
                    INSERT INTO syncState(recordType, recordID, needsUpload, isDeleted)
                    SELECT ?, id, 1, 0 FROM "\(table)" WHERE true
                    ON CONFLICT(recordType, recordID) DO UPDATE SET needsUpload = 1, systemFields = NULL, lastSyncedFields = NULL
                    """, arguments: [type.rawValue])
            }
            try db.execute(sql: "DELETE FROM syncState WHERE isDeleted = 1")
        }
    }

    // MARK: Engine metadata (CKSyncEngine state serialization, clock)

    public func syncMetadata(_ key: String) throws -> Data? {
        try writer.read { db in try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [key]) }
    }

    public func setSyncMetadata(_ key: String, _ value: Data?) throws {
        try writer.write { db in
            if let value {
                try db.execute(sql: "INSERT INTO syncMeta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [key])
            }
        }
    }

    /// Removes all local data, e.g. when the user signs out of iCloud and chooses "remove from this device".
    public func eraseAllData() throws {
        try writer.write { db in
            try db.execute(sql: #"DELETE FROM "transaction"; DELETE FROM budget; DELETE FROM savingsGoal; DELETE FROM receipt; DELETE FROM account; DELETE FROM syncState; DELETE FROM syncMeta;"#)
        }
    }

    // MARK: Helpers

    private struct IDOnly: Decodable { let id: UUID }

    private static func writeState(_ db: Database, type: SyncedRecordType, id: UUID, state: SyncState) throws {
        try db.execute(sql: """
            INSERT INTO syncState(recordType, recordID, systemFields, lastSyncedFields, fieldClocks, needsUpload, isDeleted)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(recordType, recordID) DO UPDATE SET
              systemFields = excluded.systemFields, lastSyncedFields = excluded.lastSyncedFields,
              fieldClocks = excluded.fieldClocks, needsUpload = excluded.needsUpload, isDeleted = excluded.isDeleted
            """, arguments: [type.rawValue, id, state.systemFields, state.lastSyncedFields, state.fieldClocks, state.needsUpload, state.isDeleted])
    }
}
