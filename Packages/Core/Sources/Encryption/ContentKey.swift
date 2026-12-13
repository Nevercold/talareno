// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// A 256-bit symmetric key that encrypts the content of one CloudKit zone
/// (e.g. the personal zone, later one key per group).
///
/// The key never leaves the device unencrypted except through the iCloud Keychain,
/// which is end-to-end encrypted independent of Advanced Data Protection.
public struct ContentKey: Sendable {
    /// Stable identifier, stored in plaintext next to each record so the right key can be found.
    public let id: UUID
    let key: SymmetricKey

    /// Generates a new random key.
    public init() {
        self.id = UUID()
        self.key = SymmetricKey(size: .bits256)
    }

    /// Restores a key from its raw bytes (e.g. from the keychain or a recovery code).
    public init(id: UUID, rawRepresentation: Data) throws {
        guard rawRepresentation.count == 32 else { throw EncryptionError.invalidKeyLength }
        self.id = id
        self.key = SymmetricKey(data: rawRepresentation)
    }

    /// Raw key bytes for storage in the keychain. Handle with care.
    public var rawRepresentation: Data {
        key.withUnsafeBytes { Data($0) }
    }
}

public enum EncryptionError: Error, Equatable, Sendable {
    case invalidKeyLength
    case unsupportedFormatVersion(UInt8)
    case malformedCiphertext
    case keyMismatch(expected: UUID, got: UUID)
    /// Authentication failed: wrong key, wrong record context or tampered data.
    case authenticationFailed
    case integrityCheckFailed
    /// Passphrase shorter than `PassphraseCipher.minimumPassphraseLength`.
    case weakPassphrase
}
