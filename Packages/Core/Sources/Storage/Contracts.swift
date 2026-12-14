// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import GRDB

/// The user's changes to a detected contract: an own name, or "not a contract" (hidden).
/// Contracts themselves are detected from the bookings each time; this only keeps what the user decided.
/// One record per payee, with an id derived from the payee key so two devices never create two.
public struct ContractSetting: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var payeeKey: String
    public var name: String?
    public var isHidden: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "contractSetting"

    public init(payeeKey: String, name: String? = nil, isHidden: Bool = false, now: Date = Date()) {
        self.id = Self.id(for: payeeKey)
        self.payeeKey = payeeKey
        self.name = name
        self.isHidden = isHidden
        self.createdAt = now
        self.updatedAt = now
    }

    public static func id(for payeeKey: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("talareno-contract/\(payeeKey)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension AppDatabase {
    /// Settings by payee key.
    public func contractSettings() throws -> [String: ContractSetting] {
        try writer.read { db in
            Dictionary(try ContractSetting.fetchAll(db).map { ($0.payeeKey, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    public func save(_ setting: ContractSetting) throws {
        var setting = setting
        try writer.write { db in
            setting.updatedAt = Date()
            try setting.save(db)
            try markDirty(db, type: SyncedRecordType.contractSetting.rawValue, id: setting.id)
        }
    }

    static func registerContractMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v9-contracts") { db in
            try db.create(table: "contractSetting") { t in
                t.primaryKey("id", .blob)
                t.column("payeeKey", .text).notNull().unique()
                t.column("name", .text)
                t.column("isHidden", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }
    }
}
