// SPDX-License-Identifier: MPL-2.0

import Foundation
import Security

/// Storage for content keys.
public protocol KeyStore: Sendable {
    func save(_ key: ContentKey) throws
    func load(id: UUID) throws -> ContentKey?
    func delete(id: UUID) throws
}

/// Stores content keys in the iCloud Keychain.
///
/// - `kSecAttrSynchronizable`: syncs to the user's other devices, end-to-end encrypted by Apple
///   independent of Advanced Data Protection.
/// - `kSecAttrAccessibleAfterFirstUnlock`: readable while the device is locked (after the first
///   unlock), which background sync, widgets and App Intents need. Synchronizable items cannot
///   use `ThisDeviceOnly` or biometric access control. See docs/architecture.md.
public struct KeychainKeyStore: KeyStore {
    public let service: String
    public let accessGroup: String?
    public let synchronizable: Bool

    public init(service: String = "digital.wltr.talareno.content-keys", accessGroup: String? = nil, synchronizable: Bool = true) {
        self.service = service
        self.accessGroup = accessGroup
        self.synchronizable = synchronizable
    }

    public enum Error: Swift.Error, Equatable {
        case unexpectedStatus(OSStatus)
        case corruptItem
    }

    public func save(_ key: ContentKey) throws {
        var query = baseQuery(id: key.id)
        let attributes: [String: Any] = [kSecValueData as String: key.rawRepresentation]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            query[kSecValueData as String] = key.rawRepresentation
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Error.unexpectedStatus(addStatus) }
        default:
            throw Error.unexpectedStatus(updateStatus)
        }
    }

    public func load(id: UUID) throws -> ContentKey? {
        var query = baseQuery(id: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw Error.corruptItem }
            return try ContentKey(id: id, rawRepresentation: data)
        case errSecItemNotFound:
            return nil
        default:
            throw Error.unexpectedStatus(status)
        }
    }

    public func delete(id: UUID) throws {
        let status = SecItemDelete(baseQuery(id: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error.unexpectedStatus(status) }
    }

    private func baseQuery(id: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: synchronizable ? kCFBooleanTrue! : kCFBooleanFalse!,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}

/// In-memory key store for tests and previews.
public final class InMemoryKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [UUID: Data] = [:]

    public init() {}

    public func save(_ key: ContentKey) throws {
        lock.withLock { keys[key.id] = key.rawRepresentation }
    }

    public func load(id: UUID) throws -> ContentKey? {
        guard let data = lock.withLock({ keys[id] }) else { return nil }
        return try ContentKey(id: id, rawRepresentation: data)
    }

    public func delete(id: UUID) throws {
        _ = lock.withLock { keys.removeValue(forKey: id) }
    }
}
