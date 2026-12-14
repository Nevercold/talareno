// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Money

/// A shared group (trip, flat share, …). Lives in its own CloudKit zone, shared with the members and
/// encrypted with its own group key.
public struct GroupRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case trip, household, couple, other
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var symbol: String
    public var currencyCode: String
    /// CloudKit zone name (`G-<id>`); the zone owner is stored locally in `groupLocal`.
    public var zoneName: String
    /// Id of the content key that encrypts this group's records.
    public var keyID: UUID
    public var isArchived: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "group"

    public init(id: UUID = UUID(), name: String, kind: Kind = .trip, symbol: String = "airplane", currency: Currency = .eur, keyID: UUID, now: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.symbol = symbol
        self.currencyCode = currency.code
        self.zoneName = "G-" + id.uuidString
        self.keyID = keyID
        self.isArchived = false
        self.createdAt = now
        self.updatedAt = now
    }

    public var currency: Currency { Currency(code: currencyCode) ?? .eur }
}

/// A person in a group. Placeholders are people without the app (they can claim the entry later).
public struct GroupMember: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var groupID: UUID
    public var name: String
    /// IBAN for GiroCode payments to this member (optional, entered by the member).
    public var iban: String?
    /// CloudKit user record name once the member joined with the app.
    public var userRecordName: String?
    public var isRemoved: Bool
    public var createdAt: Date
    /// X25519 public key of the member's identity (`MemberIdentity`); new group keys are sealed to it.
    public var publicKey: Data?
    /// The group's shared pot ("Reisekasse"): members pay into it, expenses can be paid from it.
    public var isPot: Bool

    public static let databaseTableName = "groupMember"

    public init(id: UUID = UUID(), groupID: UUID, name: String, iban: String? = nil, userRecordName: String? = nil, isPot: Bool = false, now: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.iban = iban
        self.userRecordName = userRecordName
        self.isRemoved = false
        self.createdAt = now
        self.publicKey = nil
        self.isPot = isPot
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        groupID = try c.decode(UUID.self, forKey: .groupID)
        name = try c.decode(String.self, forKey: .name)
        iban = try c.decodeIfPresent(String.self, forKey: .iban)
        userRecordName = try c.decodeIfPresent(String.self, forKey: .userRecordName)
        isRemoved = try c.decodeIfPresent(Bool.self, forKey: .isRemoved) ?? false
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        publicKey = try c.decodeIfPresent(Data.self, forKey: .publicKey)
        isPot = try c.decodeIfPresent(Bool.self, forKey: .isPot) ?? false
    }

    public var isPlaceholder: Bool { userRecordName == nil && !isPot }
}

/// One key rotation of a group: the new group key, sealed to every remaining member's identity, signed
/// by the group owner. The record itself is encrypted with the previous group key, so only people who
/// were members until now can read it – and only the recipients can open their envelope.
public struct GroupKeyRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    /// Signed content: everything a member checks before adopting the new key.
    public struct Content: Codable, Hashable, Sendable {
        public var groupID: UUID
        public var keyID: UUID
        public var previousKeyID: UUID
        public var envelopes: [Data]

        public init(groupID: UUID, keyID: UUID, previousKeyID: UUID, envelopes: [Data]) {
            self.groupID = groupID
            self.keyID = keyID
            self.previousKeyID = previousKeyID
            self.envelopes = envelopes
        }
    }

    /// Equal to the new key's id.
    public var id: UUID
    public var groupID: UUID
    public var previousKeyID: UUID
    /// JSON of `Content`, exactly as signed (never re-encoded before verifying).
    public var content: Data
    public var signature: Data
    public var createdAt: Date

    public static let databaseTableName = "groupKey"

    public init(content: Content, contentData: Data, signature: Data, now: Date = Date()) {
        self.id = content.keyID
        self.groupID = content.groupID
        self.previousKeyID = content.previousKeyID
        self.content = contentData
        self.signature = signature
        self.createdAt = now
    }
}

/// An expense in a group. `splitJSON` holds a `Splitting.SplitRule`.
public struct GroupExpense: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var groupID: UUID
    public var title: String
    /// Amount in the group currency (minor units).
    public var amountMinor: Int64
    public var currencyCode: String
    /// Original amount for foreign-currency expenses, with the fixed rate used.
    public var originalAmountMinor: Int64?
    public var originalCurrencyCode: String?
    public var exchangeRate: String?
    /// ISO date `yyyy-MM-dd`.
    public var date: String
    public var payerID: UUID
    public var splitJSON: String
    public var categoryKey: String?
    public var note: String?
    /// Member who created the entry (shown as author).
    public var createdByID: UUID?
    /// Soft delete: the expense sits in the trash and can be restored.
    public var isDeleted: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "groupExpense"

    public init(id: UUID = UUID(), groupID: UUID, title: String, amount: Money, date: String, payerID: UUID, splitJSON: String, createdByID: UUID?, now: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.title = title
        self.amountMinor = amount.minorUnits
        self.currencyCode = amount.currency.code
        self.originalAmountMinor = nil
        self.originalCurrencyCode = nil
        self.exchangeRate = nil
        self.date = date
        self.payerID = payerID
        self.splitJSON = splitJSON
        self.categoryKey = nil
        self.note = nil
        self.createdByID = createdByID
        self.isDeleted = false
        self.createdAt = now
        self.updatedAt = now
    }

    public var amount: Money { Money(minorUnits: amountMinor, currency: Currency(code: currencyCode) ?? .eur) }
}

/// A recorded payment between two members ("als bezahlt markieren").
public struct GroupSettlement: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var groupID: UUID
    public var fromID: UUID
    public var toID: UUID
    public var amountMinor: Int64
    public var currencyCode: String
    public var date: String
    public var isDeleted: Bool
    public var createdAt: Date

    public static let databaseTableName = "groupSettlement"

    public init(id: UUID = UUID(), groupID: UUID, fromID: UUID, toID: UUID, amount: Money, date: String, now: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.fromID = fromID
        self.toID = toID
        self.amountMinor = amount.minorUnits
        self.currencyCode = amount.currency.code
        self.date = date
        self.isDeleted = false
        self.createdAt = now
    }

    public var amount: Money { Money(minorUnits: amountMinor, currency: Currency(code: currencyCode) ?? .eur) }
}

/// Device-local facts about a group that are never synced: which member is "me", who owns the
/// CloudKit zone, the invitation link.
public struct GroupLocal: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var groupID: UUID
    public var myMemberID: UUID?
    /// `nil` = this user owns the zone (private database); otherwise the owner's user record name (shared database).
    public var zoneOwnerName: String?
    public var inviteURL: String?
    /// The owner deleted the shared zone; the local copy stays until the user continues the group
    /// under their own ownership or removes it.
    public var ownerLeft: Bool

    public static let databaseTableName = "groupLocal"

    public init(groupID: UUID, myMemberID: UUID?, zoneOwnerName: String?, inviteURL: String? = nil, ownerLeft: Bool = false) {
        self.groupID = groupID
        self.myMemberID = myMemberID
        self.zoneOwnerName = zoneOwnerName
        self.inviteURL = inviteURL
        self.ownerLeft = ownerLeft
    }

    public var isOwner: Bool { zoneOwnerName == nil }
}

extension AppDatabase {
    static func registerGroupMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v6-groups") { db in
            try db.create(table: "group") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("symbol", .text).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("zoneName", .text).notNull()
                t.column("keyID", .blob).notNull()
                t.column("isArchived", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "groupMember") { t in
                t.primaryKey("id", .blob)
                t.column("groupID", .blob).notNull().indexed().references("group", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("iban", .text)
                t.column("userRecordName", .text)
                t.column("isRemoved", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "groupExpense") { t in
                t.primaryKey("id", .blob)
                t.column("groupID", .blob).notNull().indexed().references("group", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("originalAmountMinor", .integer)
                t.column("originalCurrencyCode", .text)
                t.column("exchangeRate", .text)
                t.column("date", .text).notNull()
                t.column("payerID", .blob).notNull()
                t.column("splitJSON", .text).notNull()
                t.column("categoryKey", .text)
                t.column("note", .text)
                t.column("createdByID", .blob)
                t.column("isDeleted", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "groupSettlement") { t in
                t.primaryKey("id", .blob)
                t.column("groupID", .blob).notNull().indexed().references("group", onDelete: .cascade)
                t.column("fromID", .blob).notNull()
                t.column("toID", .blob).notNull()
                t.column("amountMinor", .integer).notNull()
                t.column("currencyCode", .text).notNull()
                t.column("date", .text).notNull()
                t.column("isDeleted", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "groupLocal") { t in
                t.primaryKey("groupID", .blob).references("group", onDelete: .cascade)
                t.column("myMemberID", .blob)
                t.column("zoneOwnerName", .text)
                t.column("inviteURL", .text)
            }
        }
        migrator.registerMigration("v7-group-keys") { db in
            try db.alter(table: "groupMember") { t in
                t.add(column: "publicKey", .blob)
                t.add(column: "isPot", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "groupLocal") { t in
                t.add(column: "ownerLeft", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "groupJoinRequest") { t in
                t.primaryKey("id", .blob)
                t.column("groupID", .blob).notNull().indexed().references("group", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("publicKey", .blob).notNull()
                t.column("creatorRecordName", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "groupKey") { t in
                t.primaryKey("id", .blob)
                t.column("groupID", .blob).notNull().indexed().references("group", onDelete: .cascade)
                t.column("previousKeyID", .blob).notNull()
                t.column("content", .blob).notNull()
                t.column("signature", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
    }

    // MARK: Groups

    public func groups(includeArchived: Bool = false) throws -> [GroupRecord] {
        try writer.read { db in
            var request = GroupRecord.order(Column("createdAt").desc)
            if !includeArchived { request = request.filter(Column("isArchived") == false) }
            return try request.fetchAll(db)
        }
    }

    /// Creates a group owned by this user with "me" as first member.
    @discardableResult
    public func createGroup(_ group: GroupRecord, myName: String) throws -> GroupMember {
        try writer.write { db in
            try group.insert(db)
            let me = GroupMember(groupID: group.id, name: myName)
            try me.insert(db)
            try GroupLocal(groupID: group.id, myMemberID: me.id, zoneOwnerName: nil).insert(db)
            try markDirty(db, type: SyncedRecordType.group.rawValue, id: group.id)
            try markDirty(db, type: SyncedRecordType.groupMember.rawValue, id: me.id)
            return me
        }
    }

    public func save(_ group: GroupRecord) throws {
        var group = group
        try writer.write { db in
            group.updatedAt = Date()
            try group.save(db)
            try markDirty(db, type: SyncedRecordType.group.rawValue, id: group.id)
        }
    }

    public func groupLocal(_ groupID: UUID) throws -> GroupLocal? {
        try writer.read { db in try GroupLocal.fetchOne(db, key: groupID) }
    }

    public func saveLocal(_ local: GroupLocal) throws {
        try writer.write { db in try local.save(db) }
    }

    /// Removes a group from this device only (leaving it, or after the owner deleted it).
    public func removeGroupLocally(_ groupID: UUID) throws {
        try writer.write { db in
            let ids = try UUID.fetchAll(db, sql: """
                SELECT id FROM groupMember WHERE groupID = ? UNION ALL SELECT id FROM groupExpense WHERE groupID = ?
                UNION ALL SELECT id FROM groupSettlement WHERE groupID = ? UNION ALL SELECT id FROM groupKey WHERE groupID = ?
                """, arguments: [groupID, groupID, groupID, groupID])
            _ = try GroupRecord.deleteOne(db, key: groupID)
            try db.execute(sql: "DELETE FROM syncState WHERE recordID = ?", arguments: [groupID])
            for id in ids { try db.execute(sql: "DELETE FROM syncState WHERE recordID = ?", arguments: [id]) }
        }
    }

    // MARK: Members

    public func members(of groupID: UUID, includeRemoved: Bool = false) throws -> [GroupMember] {
        try writer.read { db in
            var request = GroupMember.filter(Column("groupID") == groupID).order(Column("createdAt"))
            if !includeRemoved { request = request.filter(Column("isRemoved") == false) }
            return try request.fetchAll(db)
        }
    }

    public func save(_ member: GroupMember) throws {
        try writer.write { db in
            try member.save(db)
            try markDirty(db, type: SyncedRecordType.groupMember.rawValue, id: member.id)
        }
    }

    // MARK: Expenses and settlements

    public func expenses(of groupID: UUID, includeDeleted: Bool = false) throws -> [GroupExpense] {
        try writer.read { db in
            var request = GroupExpense.filter(Column("groupID") == groupID).order(Column("date").desc, Column("createdAt").desc)
            if !includeDeleted { request = request.filter(Column("isDeleted") == false) }
            return try request.fetchAll(db)
        }
    }

    public func save(_ expense: GroupExpense) throws {
        var expense = expense
        try writer.write { db in
            expense.updatedAt = Date()
            try expense.save(db)
            try markDirty(db, type: SyncedRecordType.groupExpense.rawValue, id: expense.id)
        }
    }

    /// Moves an expense to the trash (or restores it). Nothing is hard-deleted, so a manipulated or
    /// accidental delete by another member can be undone.
    public func setDeleted(_ deleted: Bool, expense id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE groupExpense SET isDeleted = ?, updatedAt = ? WHERE id = ?", arguments: [deleted, Date(), id])
            try markDirty(db, type: SyncedRecordType.groupExpense.rawValue, id: id)
        }
    }

    public func settlements(of groupID: UUID) throws -> [GroupSettlement] {
        try writer.read { db in
            try GroupSettlement.filter(Column("groupID") == groupID && Column("isDeleted") == false).order(Column("date").desc).fetchAll(db)
        }
    }

    public func save(_ settlement: GroupSettlement) throws {
        try writer.write { db in
            try settlement.save(db)
            try markDirty(db, type: SyncedRecordType.groupSettlement.rawValue, id: settlement.id)
        }
    }

    /// The group a group-scoped record belongs to (for routing it into the right CloudKit zone).
    public func groupID(type: SyncedRecordType, id: UUID) throws -> UUID? {
        try writer.read { db in
            switch type {
            case .group: id
            case .groupMember: try UUID.fetchOne(db, sql: "SELECT groupID FROM groupMember WHERE id = ?", arguments: [id])
            case .groupExpense: try UUID.fetchOne(db, sql: "SELECT groupID FROM groupExpense WHERE id = ?", arguments: [id])
            case .groupSettlement: try UUID.fetchOne(db, sql: "SELECT groupID FROM groupSettlement WHERE id = ?", arguments: [id])
            case .groupKey: try UUID.fetchOne(db, sql: "SELECT groupID FROM groupKey WHERE id = ?", arguments: [id])
            default: nil
            }
        }
    }

    // MARK: Key rotation

    public func groupKeyRecord(_ id: UUID) throws -> GroupKeyRecord? {
        try writer.read { db in try GroupKeyRecord.fetchOne(db, key: id) }
    }

    /// Stores a rotation written by this device: the key record, the group's new key id, and every
    /// record of the group marked for upload so it is re-encrypted with the new key.
    public func rotateGroupKey(_ record: GroupKeyRecord) throws {
        try writer.write { db in
            try record.insert(db)
            try markDirty(db, type: SyncedRecordType.groupKey.rawValue, id: record.id)
            try db.execute(sql: #"UPDATE "group" SET keyID = ?, updatedAt = ? WHERE id = ?"#, arguments: [record.id, Date(), record.groupID])
            try db.execute(sql: "UPDATE groupLocal SET inviteURL = NULL WHERE groupID = ?", arguments: [record.groupID])
            try Self.markGroupDirty(db, groupID: record.groupID)
        }
    }

    /// Adopts a rotation received from the owner: only the local key id changes (the owner re-uploads
    /// the records themselves).
    public func adoptGroupKey(_ keyID: UUID, for groupID: UUID) throws {
        try writer.write { db in
            try db.execute(sql: #"UPDATE "group" SET keyID = ? WHERE id = ?"#, arguments: [keyID, groupID])
            try db.execute(sql: "UPDATE groupLocal SET inviteURL = NULL WHERE groupID = ?", arguments: [groupID])
        }
    }

    /// Marks one record for upload again (e.g. to undo a hard delete by another member).
    public func markForUpload(type: SyncedRecordType, id: UUID) throws {
        try writer.write { db in try markDirty(db, type: type.rawValue, id: id) }
    }

    public func setOwnerLeft(_ groupID: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE groupLocal SET ownerLeft = 1 WHERE groupID = ?", arguments: [groupID])
        }
    }

    static func markGroupDirty(_ db: Database, groupID: UUID) throws {
        let tables: [(SyncedRecordType, String)] = [
            (.group, #""group" WHERE id = ?"#), (.groupMember, "groupMember WHERE groupID = ?"),
            (.groupExpense, "groupExpense WHERE groupID = ?"), (.groupSettlement, "groupSettlement WHERE groupID = ?"),
        ]
        for (type, from) in tables {
            try db.execute(sql: """
                INSERT INTO syncState(recordType, recordID, needsUpload, isDeleted)
                SELECT ?, id, 1, 0 FROM \(from)
                ON CONFLICT(recordType, recordID) DO UPDATE SET needsUpload = 1
                """, arguments: [type.rawValue, groupID])
        }
    }
}

extension AppDatabase {
    /// True if `keyID` was the previous key of a rotation in this group, i.e. has been replaced.
    public func isRotatedAway(keyID: UUID, in groupID: UUID) throws -> Bool {
        try writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM groupKey WHERE groupID = ? AND previousKeyID = ?)", arguments: [groupID, keyID]) ?? false
        }
    }
}

/// Someone who accepted the group's CloudKit share (e.g. from a Messages invitation) and asks the
/// owner for the group key. Device-local on the owner's devices; never synced.
public struct GroupJoinRequest: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var groupID: UUID
    public var name: String
    public var publicKey: Data
    /// CloudKit user record name of whoever wrote the request (to remove them when declining).
    public var creatorRecordName: String?
    public var createdAt: Date

    public static let databaseTableName = "groupJoinRequest"

    public init(id: UUID, groupID: UUID, name: String, publicKey: Data, creatorRecordName: String?, now: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.publicKey = publicKey
        self.creatorRecordName = creatorRecordName
        self.createdAt = now
    }
}

extension AppDatabase {
    public func joinRequests(for groupID: UUID? = nil) throws -> [GroupJoinRequest] {
        try writer.read { db in
            var request = GroupJoinRequest.order(Column("createdAt"))
            if let groupID { request = request.filter(Column("groupID") == groupID) }
            return try request.fetchAll(db)
        }
    }

    public func joinRequest(_ id: UUID) throws -> GroupJoinRequest? {
        try writer.read { db in try GroupJoinRequest.fetchOne(db, key: id) }
    }

    public func save(_ request: GroupJoinRequest) throws {
        try writer.write { db in try request.save(db) }
    }

    public func deleteJoinRequest(_ id: UUID) throws {
        try writer.write { db in _ = try GroupJoinRequest.deleteOne(db, key: id) }
    }
}
