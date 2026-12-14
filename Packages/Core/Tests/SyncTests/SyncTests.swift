// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Importing
import Money
import Storage
import Testing
@testable import Sync

final class FixedClock: @unchecked Sendable {
    var date: Date
    init(_ seconds: TimeInterval) { date = Date(timeIntervalSince1970: seconds) }
}

@Suite struct ClockTests {
    @Test func stringRoundTripAndOrdering() throws {
        let a = HybridLogicalClock(wallMillis: 1_765_600_000_000, counter: 3, node: "abc")
        let b = HybridLogicalClock(wallMillis: 1_765_600_000_000, counter: 10, node: "abc")
        #expect(try #require(HybridLogicalClock(a.description)) == a)
        #expect(a < b)
        #expect(a.description < b.description) // lexicographic order matches clock order
    }

    @Test func tickIsMonotonicEvenIfWallClockGoesBack() {
        let time = FixedClock(1000)
        let generator = ClockGenerator(node: "n", now: { time.date })
        let first = generator.tick()
        time.date = Date(timeIntervalSince1970: 900)
        let second = generator.tick()
        #expect(second > first)
    }

    @Test func observeAdvancesPastRemote() {
        let time = FixedClock(1000)
        let generator = ClockGenerator(node: "local", now: { time.date })
        let remote = HybridLogicalClock(wallMillis: 1_000_100, counter: 5, node: "remote")
        generator.observe(remote)
        #expect(generator.tick() > remote)
    }

    @Test func futureClocksAreClamped() {
        let now = Date(timeIntervalSince1970: 1000)
        let evil = HybridLogicalClock(wallMillis: 9_999_999_999_999, counter: 0, node: "evil")
        #expect(evil.clamped(now: now).wallMillis == 1_300_000)
    }
}

@Suite struct MergeTests {
    let old = HybridLogicalClock(wallMillis: 1, counter: 0, node: "a")
    let new = HybridLogicalClock(wallMillis: 2, counter: 0, node: "b")
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func perFieldLastWriterWins() {
        let local: [String: JSONValue] = ["purpose": .string("Miete Dez"), "note": .string("lokal"), "amountMinor": .int(-80_000)]
        let remote: [String: JSONValue] = ["purpose": .string("Miete"), "note": .string("remote"), "amountMinor": .int(-80_000)]
        let merged = FieldMerge.merge(
            local: local, localClocks: ["purpose": new, "note": old, "amountMinor": old],
            remote: remote, remoteClocks: ["purpose": old, "note": new, "amountMinor": old],
            now: now
        )
        #expect(merged.fields["purpose"] == .string("Miete Dez")) // local newer
        #expect(merged.fields["note"] == .string("remote"))       // remote newer
        #expect(merged.fields["amountMinor"] == .int(-80_000))
    }

    @Test func manipulatedFutureClockDoesNotWinForever() {
        let future = HybridLogicalClock(wallMillis: 9_999_999_999_999, counter: 0, node: "evil")
        let localRecent = HybridLogicalClock(wallMillis: 1_000_000_000 + 400_000, counter: 0, node: "me") // within drift window
        let merged = FieldMerge.merge(
            local: ["note": .string("mine")], localClocks: ["note": localRecent],
            remote: ["note": .string("evil")], remoteClocks: ["note": future],
            now: now
        )
        // Remote is clamped to now + 5 min (1_000_300_000) which is older than the local clock.
        #expect(merged.fields["note"] == .string("mine"))
    }

    @Test func clocksForUploadOnlyTickChangedFields() {
        var ticks = 0
        let fresh = HybridLogicalClock(wallMillis: 99, counter: 0, node: "x")
        let clocks = FieldMerge.clocksForUpload(
            current: ["a": .int(1), "b": .int(3), "c": .int(5)],
            lastSynced: ["a": .int(1), "b": .int(2)],
            previousClocks: ["a": old, "b": old],
            tick: { ticks += 1; return fresh }
        )
        #expect(clocks["a"] == old)
        #expect(clocks["b"] == fresh)
        #expect(clocks["c"] == fresh)
        #expect(ticks == 1)
    }

    @Test func jsonValueKeepsInt64Exact() throws {
        let json = Data(#"{"big":9007199254740993,"neg":-5,"f":1.5,"s":"x","n":null,"b":true}"#.utf8)
        let object = try JSONValue.object(fromJSON: json)
        #expect(object["big"] == .int(9_007_199_254_740_993))
        #expect(object["f"] == .double(1.5))
        #expect(try JSONValue.object(fromJSON: JSONValue.json(fromObject: object)) == object)
    }
}

@Suite struct RecordCodecTests {
    let zone = CKRecordZone.ID(zoneName: "Personal")

    @Test func encryptedRecordRoundTrip() throws {
        let keys = InMemoryKeyStore()
        let key = ContentKey()
        try keys.save(key)
        let id = UUID()
        let payload = RecordPayload(fields: ["purpose": .string("Geheim"), "amountMinor": .int(-450)], clocks: ["purpose": "0000000000000001-00000-n"])

        let record = try RecordCodec.makeRecord(type: .transaction, id: id, zoneID: zone, payload: payload, key: key, systemFields: nil)
        #expect(record.recordType == "Transaction")
        #expect(record.recordID.recordName == "Transaction.\(id.uuidString)")
        // Only the version and the encrypted payload exist; no plaintext content, no references.
        #expect(Set(record.allKeys()).isSubset(of: ["v", RecordCodec.payloadKey]))
        #expect(record.encryptedValues[RecordCodec.payloadKey] is Data)

        let (type, parsedID, decoded) = try RecordCodec.readPayload(from: record, keys: keys)
        #expect(type == .transaction)
        #expect(parsedID == id)
        #expect(decoded == payload)
    }

    @Test func payloadCannotBeMovedToAnotherRecord() throws {
        let keys = InMemoryKeyStore()
        let key = ContentKey()
        try keys.save(key)
        let original = try RecordCodec.makeRecord(type: .transaction, id: UUID(), zoneID: zone, payload: RecordPayload(fields: [:], clocks: [:]), key: key, systemFields: nil)
        let victim = CKRecord(recordType: "Transaction", recordID: CKRecord.ID(recordName: "Transaction.\(UUID().uuidString)", zoneID: zone))
        victim.encryptedValues[RecordCodec.payloadKey] = original.encryptedValues[RecordCodec.payloadKey] as? Data
        #expect(throws: EncryptionError.authenticationFailed) { try RecordCodec.readPayload(from: victim, keys: keys) }
    }

    @Test func missingKeyIsReported() throws {
        let key = ContentKey()
        let record = try RecordCodec.makeRecord(type: .account, id: UUID(), zoneID: zone, payload: RecordPayload(fields: [:], clocks: [:]), key: key, systemFields: nil)
        #expect(throws: SyncError.missingKey(key.id)) { try RecordCodec.readPayload(from: record, keys: InMemoryKeyStore()) }
    }

    @Test func systemFieldsRoundTrip() throws {
        let record = CKRecord(recordType: "Account", recordID: CKRecord.ID(recordName: "Account.\(UUID().uuidString)", zoneID: zone))
        let archived = RecordCodec.archiveSystemFields(of: record)
        let restored = try #require(RecordCodec.unarchive(archived))
        #expect(restored.recordID == record.recordID)
    }

    @Test(arguments: ["Foo.123", "Transaction", "Transaction.not-a-uuid"])
    func malformedRecordNames(name: String) {
        #expect(throws: SyncError.self) { try RecordCodec.parse(recordName: name) }
    }
}

@Suite struct StorageSyncTests {
    @Test func remoteRecordIsAppliedWithoutUploadFlag() throws {
        let db = try AppDatabase.inMemory()
        let account = Account(name: "Giro")
        try db.save(account)
        let json = try #require(try db.recordJSON(type: .account, id: account.id))

        var fields = try JSONValue.object(fromJSON: json)
        fields["name"] = .string("Girokonto (umbenannt)")
        try db.applyRemote(type: .account, json: JSONValue.json(fromObject: fields), state: SyncState(systemFields: nil, lastSyncedFields: nil, fieldClocks: nil, needsUpload: false, isDeleted: false))

        #expect(try db.accounts().first?.name == "Girokonto (umbenannt)")
        #expect(try db.syncState(type: .account, id: account.id)?.needsUpload == false)
    }

    @Test func markSyncedKeepsUploadFlagWhenChangedMeanwhile() throws {
        let db = try AppDatabase.inMemory()
        var account = Account(name: "Giro")
        try db.save(account)
        let uploaded = try #require(try db.recordJSON(type: .account, id: account.id))
        account.name = "Neu"
        try db.save(account)
        try db.markSynced(type: .account, id: account.id, state: SyncState(systemFields: Data([1]), lastSyncedFields: uploaded, fieldClocks: nil, needsUpload: false, isDeleted: false), uploadedJSON: uploaded)
        #expect(try db.syncState(type: .account, id: account.id)?.needsUpload == true)
    }

    @Test func markAllForUploadAfterReset() throws {
        let db = try AppDatabase.inMemory()
        try db.save(Account(name: "A"))
        try db.markAllForUpload()
        let pending = try db.pendingUploads()
        #expect(pending.contains { $0.type == "Account" })
        #expect(pending.filter { $0.type == "TransactionCategory" }.count == 16)
    }

    @Test func metadata() throws {
        let db = try AppDatabase.inMemory()
        try db.setSyncMetadata("k", Data([1, 2]))
        #expect(try db.syncMetadata("k") == Data([1, 2]))
        try db.setSyncMetadata("k", nil)
        #expect(try db.syncMetadata("k") == nil)
    }
}

@Suite struct ReceiptAssetTests {
    @Test func encryptedAssetRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asset-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = ReceiptFileStore(directory: root.appending(path: "a"))
        let target = ReceiptFileStore(directory: root.appending(path: "b"))
        let id = UUID()
        let original = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0) })
        try source.store(original, thumbnail: Data("thumb".utf8), for: id)

        var fields: [String: JSONValue] = ["id": .string(id.uuidString)]
        let assetURL = try #require(try ReceiptAssets.prepareUpload(id: id, fields: &fields, lastSynced: nil, files: source))
        // The uploaded blob is ciphertext, not the original bytes.
        #expect(try Data(contentsOf: assetURL) != original)
        #expect(fields[ReceiptAssets.keyField] != nil)

        let record = CKRecord(recordType: "Receipt", recordID: CKRecord.ID(recordName: "Receipt.\(id.uuidString)", zoneID: CKRecordZone.ID(zoneName: "Personal")))
        record[ReceiptAssets.assetField] = CKAsset(fileURL: assetURL)
        try ReceiptAssets.storeDownloaded(record: record, id: id, fields: fields, files: target)
        #expect(try target.data(for: id) == original)
        #expect(target.thumbnail(for: id) == Data("thumb".utf8))

        // Second upload of unchanged receipt: no new asset, key fields carried over.
        var again: [String: JSONValue] = [:]
        #expect(try ReceiptAssets.prepareUpload(id: id, fields: &again, lastSynced: fields, files: source) == nil)
        #expect(again[ReceiptAssets.keyField] == fields[ReceiptAssets.keyField])
    }
}

@Suite struct GroupInvitationTests {
    let share = URL(string: "https://www.icloud.com/share/0abcDEF123#Talareno")!

    @Test func roundTripKeepsKeyInFragment() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let invitation = GroupInvitation(shareURL: share, keyID: UUID(), key: key, ownerKey: Data(repeating: 7, count: 32))
        let url = invitation.url
        #expect(url.host() == "wltr.digital")
        #expect(url.path() == "/talareno/join")
        #expect(url.query() == nil)            // nothing in the part that is sent to a server
        #expect(url.fragment() != nil)
        #expect(GroupInvitation(url: url) == invitation)
    }

    @Test(arguments: [
        "https://evil.example/talareno/join#s=aHR0cHM6Ly93d3cuaWNsb3VkLmNvbS9zaGFyZS94&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&i=00000000-0000-0000-0000-000000000001",
        "https://wltr.digital/talareno/join",
        "https://wltr.digital/talareno/join#k=AAAA&i=00000000-0000-0000-0000-000000000001",
        "http://wltr.digital/talareno/join#s=aHR0cHM6Ly93d3cuaWNsb3VkLmNvbS9zaGFyZS94&k=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&i=00000000-0000-0000-0000-000000000001",
    ])
    func rejectsForeignOrIncompleteLinks(text: String) throws {
        #expect(GroupInvitation(url: try #require(URL(string: text))) == nil)
    }

    @Test func rejectsNonICloudShareURL() {
        let invitation = GroupInvitation(shareURL: URL(string: "https://evil.example/share")!, keyID: UUID(), key: Data(count: 32), ownerKey: Data(count: 32))
        #expect(GroupInvitation(url: invitation.url) == nil)
    }

    @Test func zoneNamesAndOrder() {
        let id = UUID()
        #expect(SyncCoordinator.groupID(zoneName: "G-\(id.uuidString)") == id)
        #expect(SyncCoordinator.groupID(zoneName: "Personal") == nil)
        #expect(SyncCoordinator.applyOrder("Group") < SyncCoordinator.applyOrder("GroupExpense"))
    }
}
