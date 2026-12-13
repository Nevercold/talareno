// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage

/// Converts between local records and CloudKit records.
///
/// A CKRecord carries **only**:
/// - record type and record name `<Type>.<UUID>` (random, no meaning),
/// - `v`: schema version (plaintext),
/// - `payload` in `encryptedValues`: our own AES-256-GCM ciphertext of all fields + field clocks.
///
/// No `CKRecord.Reference`s are used – relations (e.g. transaction → account) live inside the
/// encrypted payload, so Apple does not even see the relationship graph (docs/architecture.md).
enum RecordCodec {
    static let payloadKey = "payload"
    static let versionKey = "v"
    static let schemaVersion = 1

    static func recordName(type: SyncedRecordType, id: UUID) -> String {
        "\(type.rawValue).\(id.uuidString)"
    }

    static func parse(recordName: String) throws -> (SyncedRecordType, UUID) {
        let parts = recordName.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, let type = SyncedRecordType(rawValue: String(parts[0])), let id = UUID(uuidString: String(parts[1])) else {
            throw SyncError.malformedRecordName(recordName)
        }
        return (type, id)
    }

    static func context(type: SyncedRecordType, recordName: String, zoneName: String) -> RecordContext {
        RecordContext(recordType: type.rawValue, recordName: recordName, zoneName: zoneName)
    }

    static func makeRecord(type: SyncedRecordType, id: UUID, zoneID: CKRecordZone.ID, payload: RecordPayload, key: ContentKey, systemFields: Data?) throws -> CKRecord {
        let name = recordName(type: type, id: id)
        let record = systemFields.flatMap(unarchive) ?? CKRecord(recordType: type.rawValue, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sealed = try PayloadCipher.seal(encoder.encode(payload), context: context(type: type, recordName: name, zoneName: zoneID.zoneName), key: key)
        record.encryptedValues[payloadKey] = sealed
        record[versionKey] = schemaVersion as NSNumber
        return record
    }

    static func readPayload(from record: CKRecord, keys: any KeyStore) throws -> (SyncedRecordType, UUID, RecordPayload) {
        let (type, id) = try parse(recordName: record.recordID.recordName)
        guard let sealed = record.encryptedValues[payloadKey] as? Data else { throw SyncError.malformedPayload }
        let keyID = try PayloadCipher.keyID(of: sealed)
        guard let key = try keys.load(id: keyID) else { throw SyncError.missingKey(keyID) }
        let plaintext = try PayloadCipher.open(sealed, context: context(type: type, recordName: record.recordID.recordName, zoneName: record.recordID.zoneID.zoneName), key: key)
        let payload = try JSONDecoder().decode(RecordPayload.self, from: plaintext)
        return (type, id, payload)
    }

    static func archiveSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func unarchive(_ data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }
}
