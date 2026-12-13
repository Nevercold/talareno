// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// Identifies the record a payload belongs to. Bound into the ciphertext as associated data,
/// so a payload copied onto another record (or another record type) fails to decrypt.
public struct RecordContext: Hashable, Sendable {
    public let recordType: String
    public let recordName: String
    public let zoneName: String

    public init(recordType: String, recordName: String, zoneName: String) {
        self.recordType = recordType
        self.recordName = recordName
        self.zoneName = zoneName
    }
}

/// Encrypts the content fields of a record into a single opaque payload.
///
/// Format (version 1):
///
///     [1 byte version = 0x01][16 bytes key id][AES-256-GCM combined: 12 nonce | ciphertext | 16 tag]
///
/// Associated data: `"talareno.payload.v1" | zone | type | name | key id` (length-prefixed),
/// so neither the header nor the record context can be swapped without detection.
public enum PayloadCipher {
    static let formatVersion: UInt8 = 1
    static let headerLength = 1 + 16

    public static func seal(_ plaintext: Data, context: RecordContext, key: ContentKey) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: key.key, authenticating: associatedData(context, keyID: key.id))
        guard let combined = sealed.combined else { throw EncryptionError.malformedCiphertext }

        var output = Data(capacity: headerLength + combined.count)
        output.append(formatVersion)
        output.append(contentsOf: key.id.bytes)
        output.append(combined)
        return output
    }

    public static func open(_ payload: Data, context: RecordContext, key: ContentKey) throws -> Data {
        guard payload.count > headerLength + 12 + 16 else { throw EncryptionError.malformedCiphertext }
        let version = payload[payload.startIndex]
        guard version == formatVersion else { throw EncryptionError.unsupportedFormatVersion(version) }

        let keyID = try keyID(of: payload)
        guard keyID == key.id else { throw EncryptionError.keyMismatch(expected: key.id, got: keyID) }

        let combined = payload.dropFirst(headerLength)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key.key, authenticating: associatedData(context, keyID: keyID))
        } catch {
            throw EncryptionError.authenticationFailed
        }
    }

    /// Reads the key id from a payload header without decrypting, to pick the right key.
    public static func keyID(of payload: Data) throws -> UUID {
        guard payload.count >= headerLength else { throw EncryptionError.malformedCiphertext }
        let start = payload.startIndex + 1
        return UUID(bytes: payload[start..<start + 16])
    }

    // MARK: Codable convenience

    public static func seal(_ value: some Encodable, context: RecordContext, key: ContentKey) throws -> Data {
        try seal(encoder.encode(value), context: context, key: key)
    }

    public static func open<Value: Decodable>(_ type: Value.Type, from payload: Data, context: RecordContext, key: ContentKey) throws -> Value {
        try decoder.decode(type, from: open(payload, context: context, key: key))
    }

    // MARK: Internals

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    static func associatedData(_ context: RecordContext, keyID: UUID) -> Data {
        var data = Data()
        for field in ["talareno.payload.v1", context.zoneName, context.recordType, context.recordName] {
            let bytes = Data(field.utf8)
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        data.append(contentsOf: keyID.bytes)
        return data
    }
}

extension UUID {
    var bytes: [UInt8] {
        withUnsafeBytes(of: uuid) { Array($0) }
    }

    init(bytes: Data) {
        precondition(bytes.count == 16)
        var raw: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &raw) { buffer in
            buffer.copyBytes(from: bytes)
        }
        self.init(uuid: raw)
    }
}
