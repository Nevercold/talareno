// SPDX-License-Identifier: MPL-2.0

import CommonCrypto
import CryptoKit
import Foundation

/// Encrypts exports/backups with a user passphrase (docs/architecture.md: protection against losing the
/// iCloud Keychain, and for moving data).
///
/// Format: `"TLRB"` | version 0x01 | iterations (UInt32 BE) | salt (16) | AES-256-GCM combined.
/// Key derivation: PBKDF2-HMAC-SHA256 with 600 000 iterations (OWASP 2023 recommendation).
public enum PassphraseCipher {
    static let magic = Data("TLRB".utf8)
    static let version: UInt8 = 1
    public static let defaultIterations: UInt32 = 600_000
    public static let minimumPassphraseLength = 10

    public static func seal(_ plaintext: Data, passphrase: String, iterations: UInt32 = defaultIterations) throws -> Data {
        guard passphrase.count >= minimumPassphraseLength else { throw EncryptionError.weakPassphrase }
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { throw EncryptionError.malformedCiphertext }
        let key = try deriveKey(passphrase, salt: Data(salt), iterations: iterations)

        var header = magic
        header.append(version)
        withUnsafeBytes(of: iterations.bigEndian) { header.append(contentsOf: $0) }
        header.append(contentsOf: salt)

        let box = try AES.GCM.seal(plaintext, using: key, authenticating: header)
        guard let combined = box.combined else { throw EncryptionError.malformedCiphertext }
        return header + combined
    }

    public static func open(_ data: Data, passphrase: String) throws -> Data {
        let headerLength = 4 + 1 + 4 + 16
        guard data.count > headerLength + 28, data.prefix(4) == magic else { throw EncryptionError.malformedCiphertext }
        let bytes = [UInt8](data)
        guard bytes[4] == version else { throw EncryptionError.unsupportedFormatVersion(bytes[4]) }
        let iterations = bytes[5..<9].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard (100_000...10_000_000).contains(iterations) else { throw EncryptionError.malformedCiphertext }
        let salt = Data(bytes[9..<25])
        let header = Data(bytes[0..<headerLength])

        let key = try deriveKey(passphrase, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(bytes[headerLength...]))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw EncryptionError.authenticationFailed // wrong passphrase or tampered file
        }
    }

    static func deriveKey(_ passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let password = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuffer in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password.map { CChar(bitPattern: $0) }, password.count,
                saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                &derived, derived.count
            )
        }
        guard status == kCCSuccess else { throw EncryptionError.malformedCiphertext }
        return SymmetricKey(data: derived)
    }
}
