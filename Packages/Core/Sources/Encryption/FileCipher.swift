// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// Encrypts files such as receipts with a fresh random key per file.
///
/// The ciphertext is uploaded as a `CKAsset`; the file key and the SHA-256 of the ciphertext
/// are stored inside the record's encrypted payload. That makes receipts end-to-end encrypted
/// regardless of whether the user has Advanced Data Protection enabled.
public enum FileCipher {
    public struct Sealed: Sendable {
        /// `AES-256-GCM combined` (12 nonce | ciphertext | 16 tag).
        public let ciphertext: Data
        /// Raw 32-byte file key – store only inside an encrypted payload.
        public let fileKey: Data
        /// SHA-256 of `ciphertext`, to detect corrupted or swapped assets before decrypting.
        public let ciphertextDigest: Data
    }

    static let associatedData = Data("talareno.file.v1".utf8)

    public static func seal(_ plaintext: Data) throws -> Sealed {
        let key = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: associatedData)
        guard let combined = box.combined else { throw EncryptionError.malformedCiphertext }
        return Sealed(
            ciphertext: combined,
            fileKey: key.withUnsafeBytes { Data($0) },
            ciphertextDigest: Data(SHA256.hash(data: combined))
        )
    }

    public static func open(_ ciphertext: Data, fileKey: Data, expectedDigest: Data) throws -> Data {
        guard fileKey.count == 32 else { throw EncryptionError.invalidKeyLength }
        guard Data(SHA256.hash(data: ciphertext)) == expectedDigest else { throw EncryptionError.integrityCheckFailed }
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: SymmetricKey(data: fileKey), authenticating: associatedData)
        } catch {
            throw EncryptionError.authenticationFailed
        }
    }
}
