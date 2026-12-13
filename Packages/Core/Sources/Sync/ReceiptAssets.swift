// SPDX-License-Identifier: MPL-2.0

import CloudKit
import Encryption
import Foundation
import Storage

/// Receipt files travel as `CKAsset`, encrypted with a per-file key (FileCipher, docs/architecture.md).
/// The key, the ciphertext digest and the small thumbnail live in the record's encrypted payload
/// under reserved field names (prefixed `_`), so Apple only sees an opaque blob.
enum ReceiptAssets {
    static let assetField = "file"
    static let keyField = "_fileKey"
    static let digestField = "_fileDigest"
    static let thumbnailField = "_thumb"

    /// Adds the asset fields for an upload. Returns the temporary ciphertext file to attach
    /// (only on the first upload – later metadata changes keep the existing server asset).
    static func prepareUpload(id: UUID, fields: inout [String: JSONValue], lastSynced: [String: JSONValue]?, files: ReceiptFileStore) throws -> URL? {
        if let lastSynced, let key = lastSynced[keyField], let digest = lastSynced[digestField] {
            fields[keyField] = key
            fields[digestField] = digest
            if let thumbnail = lastSynced[thumbnailField] { fields[thumbnailField] = thumbnail }
            return nil
        }
        guard files.hasFile(for: id) else { return nil }
        let sealed = try FileCipher.seal(try files.data(for: id))
        fields[keyField] = .string(sealed.fileKey.base64EncodedString())
        fields[digestField] = .string(sealed.ciphertextDigest.base64EncodedString())
        if let thumbnail = files.thumbnail(for: id), thumbnail.count < 64_000 {
            fields[thumbnailField] = .string(thumbnail.base64EncodedString())
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "talareno-upload")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: UUID().uuidString)
        try sealed.ciphertext.write(to: url, options: [.atomic])
        return url
    }

    /// Decrypts a downloaded asset into the local receipt store.
    static func storeDownloaded(record: CKRecord, id: UUID, fields: [String: JSONValue], files: ReceiptFileStore) throws {
        guard case let .string(keyText)? = fields[keyField], case let .string(digestText)? = fields[digestField],
              let key = Data(base64Encoded: keyText), let digest = Data(base64Encoded: digestText)
        else { return }
        var thumbnail: Data?
        if case let .string(thumbText)? = fields[thumbnailField] { thumbnail = Data(base64Encoded: thumbText) }
        guard let asset = record[assetField] as? CKAsset, let url = asset.fileURL else {
            // Asset not included in this fetch – keep at least the thumbnail.
            if let thumbnail, !files.hasFile(for: id) { try files.storeThumbnailOnly(thumbnail, for: id) }
            return
        }
        let plaintext = try FileCipher.open(try Data(contentsOf: url), fileKey: key, expectedDigest: digest)
        try files.store(plaintext, thumbnail: thumbnail, for: id)
    }
}
