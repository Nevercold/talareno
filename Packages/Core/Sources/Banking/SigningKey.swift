// SPDX-License-Identifier: MPL-2.0

import Foundation
import Security

public enum BankingError: Error, Equatable, Sendable {
    case keyGenerationFailed(String)
    case keyNotFound
    case signingFailed(String)
    case publicKeyUnavailable
    case invalidResponse
    case http(status: Int, code: String?, message: String?)
    /// The bank allows only a few unattended fetches per day; retry after the given date.
    case rateLimited(retryAfter: Date)
    case sessionExpired
    case authorizationDenied(String)
    case stateMismatch
    case invalidCallback
}

/// The RSA key of the user's own Enable Banking application.
///
/// It is generated on the device and never exported: only a self-signed certificate with the
/// public key is handed to the user for upload in the Enable Banking Control Panel.
public struct SigningKey: @unchecked Sendable {
    let privateKey: SecKey
    /// Enable Banking application id, used as JWT `kid`. Set after the user registered the app.
    public var applicationID: String?

    init(privateKey: SecKey, applicationID: String? = nil) {
        self.privateKey = privateKey
        self.applicationID = applicationID
    }

    public static let keySizeInBits = 3072

    /// Generates a key that only lives in memory (tests, previews).
    public static func ephemeral() throws -> SigningKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: keySizeInBits,
        ]
        return SigningKey(privateKey: try create(attributes))
    }

    public var publicKey: SecKey {
        get throws {
            guard let key = SecKeyCopyPublicKey(privateKey) else { throw BankingError.publicKeyUnavailable }
            return key
        }
    }

    /// RSASSA-PKCS1-v1_5 with SHA-256 (JWT `RS256`, X.509 `sha256WithRSAEncryption`).
    public func sign(_ data: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, &error) else {
            throw BankingError.signingFailed(error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown")
        }
        return signature as Data
    }

    static func create(_ attributes: [String: Any]) throws -> SecKey {
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw BankingError.keyGenerationFailed(error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown")
        }
        return key
    }
}

/// Persists the signing key in the keychain.
///
/// Synchronizable by default (iCloud Keychain, end-to-end encrypted) so the key is available on
/// all of the user's devices; `AfterFirstUnlock` so background fetches work while locked.
/// See docs/architecture.md.
public struct SigningKeyStore: Sendable {
    public let tag: Data
    public let synchronizable: Bool
    public let accessGroup: String?

    public init(tag: String = "digital.wltr.talareno.enablebanking.signing-key", synchronizable: Bool = true, accessGroup: String? = nil) {
        self.tag = Data(tag.utf8)
        self.synchronizable = synchronizable
        self.accessGroup = accessGroup
    }

    /// Creates and stores a new key, replacing an existing one (key rotation).
    public func generate() throws -> SigningKey {
        try delete()
        var attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: SigningKey.keySizeInBits,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: synchronizable,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                kSecAttrIsExtractable as String: false,
            ] as [String: Any],
        ]
        if let accessGroup { attributes[kSecAttrAccessGroup as String] = accessGroup }
        return SigningKey(privateKey: try SigningKey.create(attributes))
    }

    public func load() throws -> SigningKey? {
        var query = baseQuery
        query[kSecReturnRef as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let result, CFGetTypeID(result) == SecKeyGetTypeID() else { throw BankingError.keyNotFound }
            return SigningKey(privateKey: result as! SecKey) // swiftlint:disable:this force_cast – type checked above
        case errSecItemNotFound:
            return nil
        default:
            throw BankingError.keyGenerationFailed("keychain status \(status)")
        }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw BankingError.keyGenerationFailed("keychain status \(status)")
        }
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrApplicationTag as String: tag,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: synchronizable,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}
