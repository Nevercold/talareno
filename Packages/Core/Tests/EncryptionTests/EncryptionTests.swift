// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import Encryption

struct Transaction: Codable, Equatable {
    var payee: String
    var amountMinorUnits: Int64
    var booked: Date
}

@Suite struct PayloadCipherTests {
    let key = ContentKey()
    let context = RecordContext(recordType: "Transaction", recordName: "A1B2", zoneName: "Personal")
    let value = Transaction(payee: "Bäckerei Müller", amountMinorUnits: -450, booked: Date(timeIntervalSince1970: 1_765_000_000))

    @Test func roundTrip() throws {
        let payload = try PayloadCipher.seal(value, context: context, key: key)
        #expect(try PayloadCipher.open(Transaction.self, from: payload, context: context, key: key) == value)
    }

    @Test func plaintextIsNotVisible() throws {
        let payload = try PayloadCipher.seal(value, context: context, key: key)
        #expect(payload.range(of: Data("Müller".utf8)) == nil)
        #expect(payload.first == PayloadCipher.formatVersion)
        #expect(try PayloadCipher.keyID(of: payload) == key.id)
    }

    @Test func freshNoncePerSeal() throws {
        let first = try PayloadCipher.seal(value, context: context, key: key)
        let second = try PayloadCipher.seal(value, context: context, key: key)
        #expect(first != second)
    }

    @Test func wrongKeyIsRejected() throws {
        let payload = try PayloadCipher.seal(value, context: context, key: key)
        let other = ContentKey()
        #expect(throws: EncryptionError.keyMismatch(expected: other.id, got: key.id)) {
            try PayloadCipher.open(payload, context: context, key: other)
        }
        // Same id, different bytes (e.g. corrupted keychain item).
        let impostor = try ContentKey(id: key.id, rawRepresentation: Data(repeating: 7, count: 32))
        #expect(throws: EncryptionError.authenticationFailed) {
            try PayloadCipher.open(payload, context: context, key: impostor)
        }
    }

    @Test(arguments: [
        RecordContext(recordType: "Transaction", recordName: "OTHER", zoneName: "Personal"),
        RecordContext(recordType: "Account", recordName: "A1B2", zoneName: "Personal"),
        RecordContext(recordType: "Transaction", recordName: "A1B2", zoneName: "G-123"),
    ])
    func payloadIsBoundToRecord(otherContext: RecordContext) throws {
        let payload = try PayloadCipher.seal(value, context: context, key: key)
        #expect(throws: EncryptionError.authenticationFailed) {
            try PayloadCipher.open(payload, context: otherContext, key: key)
        }
    }

    @Test func tamperingIsDetected() throws {
        var payload = try PayloadCipher.seal(value, context: context, key: key)
        let index = payload.index(payload.endIndex, offsetBy: -20)
        payload[index] ^= 0x01
        #expect(throws: EncryptionError.authenticationFailed) {
            try PayloadCipher.open(payload, context: context, key: key)
        }
    }

    @Test func malformedAndUnknownVersions() throws {
        #expect(throws: EncryptionError.malformedCiphertext) {
            try PayloadCipher.open(Data([1, 2, 3]), context: context, key: key)
        }
        var payload = try PayloadCipher.seal(value, context: context, key: key)
        payload[payload.startIndex] = 9
        #expect(throws: EncryptionError.unsupportedFormatVersion(9)) {
            try PayloadCipher.open(payload, context: context, key: key)
        }
    }

    @Test func associatedDataIsUnambiguous() {
        // Length prefixes prevent "ab" + "c" colliding with "a" + "bc".
        let a = PayloadCipher.associatedData(RecordContext(recordType: "ab", recordName: "c", zoneName: "z"), keyID: key.id)
        let b = PayloadCipher.associatedData(RecordContext(recordType: "a", recordName: "bc", zoneName: "z"), keyID: key.id)
        #expect(a != b)
    }
}

@Suite struct FileCipherTests {
    let receipt = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test func roundTrip() throws {
        let sealed = try FileCipher.seal(receipt)
        #expect(sealed.fileKey.count == 32)
        #expect(try FileCipher.open(sealed.ciphertext, fileKey: sealed.fileKey, expectedDigest: sealed.ciphertextDigest) == receipt)
    }

    @Test func swappedAssetIsDetected() throws {
        let first = try FileCipher.seal(receipt)
        let second = try FileCipher.seal(Data("other".utf8))
        #expect(throws: EncryptionError.integrityCheckFailed) {
            try FileCipher.open(second.ciphertext, fileKey: first.fileKey, expectedDigest: first.ciphertextDigest)
        }
    }

    @Test func wrongKeyFails() throws {
        let sealed = try FileCipher.seal(receipt)
        #expect(throws: EncryptionError.authenticationFailed) {
            try FileCipher.open(sealed.ciphertext, fileKey: Data(repeating: 0, count: 32), expectedDigest: sealed.ciphertextDigest)
        }
    }
}

@Suite struct KeyStoreTests {
    @Test func inMemoryStore() throws {
        let store = InMemoryKeyStore()
        let key = ContentKey()
        try store.save(key)
        #expect(try store.load(id: key.id)?.rawRepresentation == key.rawRepresentation)
        try store.delete(id: key.id)
        #expect(try store.load(id: key.id) == nil)
    }

    @Test func rejectsWrongKeyLength() {
        #expect(throws: EncryptionError.invalidKeyLength) { try ContentKey(id: UUID(), rawRepresentation: Data(count: 16)) }
    }

    @Test func uuidByteRoundTrip() {
        let id = UUID()
        #expect(UUID(bytes: Data(id.bytes)) == id)
    }
}

@Suite struct PassphraseCipherTests {
    @Test func roundTripAndWrongPassphrase() throws {
        let data = Data("Kontostand 1.234,56".utf8)
        let sealed = try PassphraseCipher.seal(data, passphrase: "korrekt pferd batterie", iterations: 100_000)
        #expect(sealed.prefix(4) == Data("TLRB".utf8))
        #expect(try PassphraseCipher.open(sealed, passphrase: "korrekt pferd batterie") == data)
        #expect(throws: EncryptionError.authenticationFailed) { try PassphraseCipher.open(sealed, passphrase: "falsch falsch falsch") }
    }

    @Test func rejectsWeakPassphraseAndTampering() throws {
        #expect(throws: EncryptionError.weakPassphrase) { try PassphraseCipher.seal(Data(), passphrase: "kurz") }
        var sealed = try PassphraseCipher.seal(Data("x".utf8), passphrase: "ausreichend lang", iterations: 100_000)
        sealed[6] ^= 0xFF // iteration count in header is authenticated
        #expect(throws: (any Error).self) { try PassphraseCipher.open(sealed, passphrase: "ausreichend lang") }
    }
}
