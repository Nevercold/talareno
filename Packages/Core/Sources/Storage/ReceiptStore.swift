// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import GRDB

/// Metadata of a receipt file attached to a transaction.
public struct ReceiptRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public var id: UUID
    public var transactionID: UUID?
    /// UTType identifier of the stored (sanitised) file, e.g. `public.heic` or `com.adobe.pdf`.
    public var contentType: String
    public var byteCount: Int
    /// SHA-256 of the stored file, hex.
    public var digest: String
    public var recognizedText: String?
    /// "Only for me" – never shared into a group (docs/architecture.md).
    public var isPrivate: Bool
    public var createdAt: Date
    /// ISO date until which the warranty runs, for reminders.
    public var warrantyUntil: String?

    public static let databaseTableName = "receipt"
}

/// Stores receipt files in the app container with the strongest file protection (`complete`,
/// docs/architecture.md): readable only while the device is unlocked.
public struct ReceiptFileStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func url(for id: UUID, thumbnail: Bool = false) -> URL {
        directory.appending(path: id.uuidString + (thumbnail ? ".thumb" : ".bin"))
    }

    func write(_ data: Data, id: UUID, thumbnail: Bool) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url(for: id, thumbnail: thumbnail), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url(for: id, thumbnail: thumbnail), options: [.atomic])
        #endif
    }

    /// Stores a file that arrived through sync.
    public func store(_ data: Data, thumbnail: Data?, for id: UUID) throws {
        try write(data, id: id, thumbnail: false)
        if let thumbnail { try write(thumbnail, id: id, thumbnail: true) }
    }

    public func storeThumbnailOnly(_ thumbnail: Data, for id: UUID) throws {
        try write(thumbnail, id: id, thumbnail: true)
    }

    public func hasFile(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path)
    }

    public func data(for id: UUID) throws -> Data {
        try Data(contentsOf: url(for: id))
    }

    public func thumbnail(for id: UUID) -> Data? {
        try? Data(contentsOf: url(for: id, thumbnail: true))
    }

    func delete(id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
        try? FileManager.default.removeItem(at: url(for: id, thumbnail: true))
    }
}

extension AppDatabase {
    /// Stores an already sanitised receipt file (see `Receipts.ImageSanitizer`) and its metadata.
    @discardableResult
    public func addReceipt(data: Data, thumbnail: Data?, contentType: String, transactionID: UUID?, recognizedText: String?, isPrivate: Bool = false, files: ReceiptFileStore) throws -> ReceiptRecord {
        let receipt = ReceiptRecord(
            id: UUID(), transactionID: transactionID, contentType: contentType, byteCount: data.count,
            digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            recognizedText: recognizedText, isPrivate: isPrivate, createdAt: Date(), warrantyUntil: nil
        )
        try files.write(data, id: receipt.id, thumbnail: false)
        if let thumbnail { try files.write(thumbnail, id: receipt.id, thumbnail: true) }
        do {
            try writer.write { db in
                try receipt.insert(db)
                try markDirty(db, type: SyncedRecordType.receipt.rawValue, id: receipt.id)
            }
        } catch {
            files.delete(id: receipt.id) // no orphaned files
            throw error
        }
        return receipt
    }

    public func receipts(forTransaction id: UUID) throws -> [ReceiptRecord] {
        try writer.read { db in
            try ReceiptRecord.filter(Column("transactionID") == id).order(Column("createdAt")).fetchAll(db)
        }
    }

    public func receiptCounts() throws -> [UUID: Int] {
        try writer.read { db in
            var counts: [UUID: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT transactionID, COUNT(*) AS n FROM receipt WHERE transactionID IS NOT NULL GROUP BY transactionID") {
                if let id: UUID = row["transactionID"] { counts[id] = row["n"] }
            }
            return counts
        }
    }

    public func attachReceipt(_ receiptID: UUID, to transactionID: UUID?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE receipt SET transactionID = ? WHERE id = ?", arguments: [transactionID, receiptID])
            try markDirty(db, type: SyncedRecordType.receipt.rawValue, id: receiptID)
        }
    }

    public func deleteReceipt(_ id: UUID, files: ReceiptFileStore) throws {
        try writer.write { db in
            _ = try ReceiptRecord.deleteOne(db, key: id)
            try markDeleted(db, type: SyncedRecordType.receipt.rawValue, id: id)
        }
        files.delete(id: id)
    }

    /// Full-text search over recognised receipt text (local only).
    public func searchReceipts(_ text: String) throws -> [ReceiptRecord] {
        try writer.read { db in
            try ReceiptRecord.filter(Column("recognizedText").like("%\(text)%")).fetchAll(db)
        }
    }
}
