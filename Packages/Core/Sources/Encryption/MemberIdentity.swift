// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// The long-term identity of this iCloud user in groups.
///
/// One random 32-byte seed, kept in the (synchronised) key store like every content key, so all of the
/// user's devices share it. Two independent keys are derived from it with HKDF:
/// - an X25519 key: other members seal new group keys to it (`KeyEnvelope`),
/// - an Ed25519 key: the owner of a group signs key rotations with it.
public struct MemberIdentity: Sendable {
    /// Fixed id under which the seed lives in the key store.
    public static let storageID = UUID(uuidString: "7A1A2E00-1D00-4000-8000-000000000001")!

    public let agreementKey: Curve25519.KeyAgreement.PrivateKey
    public let signingKey: Curve25519.Signing.PrivateKey

    public init(seed: Data) throws {
        guard seed.count == 32 else { throw EncryptionError.invalidKeyLength }
        let master = SymmetricKey(data: seed)
        func derive(_ label: String) -> Data {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: master, info: Data("talareno-identity-v1/\(label)".utf8), outputByteCount: 32)
                .withUnsafeBytes { Data($0) }
        }
        agreementKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: derive("agreement"))
        signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: derive("signing"))
    }

    /// Loads the identity, creating it on first use.
    public static func loadOrCreate(in store: any KeyStore) throws -> MemberIdentity {
        if let stored = try store.load(id: storageID) {
            return try MemberIdentity(seed: stored.rawRepresentation)
        }
        let seed = ContentKey().rawRepresentation
        try store.save(try ContentKey(id: storageID, rawRepresentation: seed))
        return try MemberIdentity(seed: seed)
    }

    /// Published in the member's group entry so others can seal keys to it.
    public var publicKey: Data { agreementKey.publicKey.rawRepresentation }
    /// Pinned by members of the groups this user owns (from the invitation link).
    public var signingPublicKey: Data { signingKey.publicKey.rawRepresentation }

    public func sign(_ data: Data) throws -> Data {
        try signingKey.signature(for: data)
    }

    public static func verify(_ signature: Data, of data: Data, signer: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signer) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

/// A content key sealed to one recipient's X25519 public key (ephemeral-static ECDH, HKDF-SHA256,
/// AES-256-GCM). `context` binds the envelope to its group, so it cannot be replayed elsewhere.
public struct KeyEnvelope: Codable, Hashable, Sendable {
    public let recipient: Data
    public let ephemeral: Data
    public let sealed: Data

    public static func seal(_ key: ContentKey, to recipient: Data, context: Data) throws -> KeyEnvelope {
        let recipientKey: Curve25519.KeyAgreement.PublicKey
        do { recipientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient) } catch { throw EncryptionError.malformedCiphertext }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let wrapping = try wrappingKey(secret: ephemeral.sharedSecretFromKeyAgreement(with: recipientKey),
                                       ephemeral: ephemeral.publicKey.rawRepresentation, recipient: recipient, context: context)
        var plaintext = withUnsafeBytes(of: key.id.uuid) { Data($0) }
        plaintext.append(key.rawRepresentation)
        let box = try AES.GCM.seal(plaintext, using: wrapping, authenticating: context)
        guard let combined = box.combined else { throw EncryptionError.malformedCiphertext }
        return KeyEnvelope(recipient: recipient, ephemeral: ephemeral.publicKey.rawRepresentation, sealed: combined)
    }

    public func open(with identity: MemberIdentity, context: Data) throws -> ContentKey {
        guard recipient == identity.publicKey else { throw EncryptionError.authenticationFailed }
        let ephemeralKey: Curve25519.KeyAgreement.PublicKey
        do { ephemeralKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral) } catch { throw EncryptionError.malformedCiphertext }
        let wrapping = try Self.wrappingKey(secret: identity.agreementKey.sharedSecretFromKeyAgreement(with: ephemeralKey),
                                            ephemeral: ephemeral, recipient: recipient, context: context)
        let plaintext: Data
        do { plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: wrapping, authenticating: context) } catch {
            throw EncryptionError.authenticationFailed
        }
        guard plaintext.count == 48 else { throw EncryptionError.malformedCiphertext }
        let id = plaintext.prefix(16).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        return try ContentKey(id: id, rawRepresentation: Data(plaintext.suffix(32)))
    }

    private init(recipient: Data, ephemeral: Data, sealed: Data) {
        self.recipient = recipient
        self.ephemeral = ephemeral
        self.sealed = sealed
    }

    private static func wrappingKey(secret: SharedSecret, ephemeral: Data, recipient: Data, context: Data) throws -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + recipient,
                                        sharedInfo: Data("talareno-group-key-v1".utf8) + context, outputByteCount: 32)
    }
}

/// Arbitrary small data sealed to one recipient's X25519 public key (same construction as
/// `KeyEnvelope`). Format: ephemeral public key (32 bytes) ‖ AES-GCM combined box.
public enum PublicKeySeal {
    public static func seal(_ data: Data, to recipient: Data, context: Data) throws -> Data {
        let recipientKey: Curve25519.KeyAgreement.PublicKey
        do { recipientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient) } catch { throw EncryptionError.malformedCiphertext }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let key = try wrappingKey(ephemeral.sharedSecretFromKeyAgreement(with: recipientKey), ephemeral: ephemeral.publicKey.rawRepresentation, recipient: recipient, context: context)
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: context).combined else { throw EncryptionError.malformedCiphertext }
        return ephemeral.publicKey.rawRepresentation + combined
    }

    public static func open(_ sealed: Data, with identity: MemberIdentity, context: Data) throws -> Data {
        guard sealed.count > 32 + 28 else { throw EncryptionError.malformedCiphertext }
        let ephemeral = Data(sealed.prefix(32))
        let ephemeralKey: Curve25519.KeyAgreement.PublicKey
        do { ephemeralKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral) } catch { throw EncryptionError.malformedCiphertext }
        let key = try wrappingKey(identity.agreementKey.sharedSecretFromKeyAgreement(with: ephemeralKey), ephemeral: ephemeral, recipient: identity.publicKey, context: context)
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed.dropFirst(32)), using: key, authenticating: context) } catch {
            throw EncryptionError.authenticationFailed
        }
    }

    private static func wrappingKey(_ secret: SharedSecret, ephemeral: Data, recipient: Data, context: Data) throws -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + recipient,
                                        sharedInfo: Data("talareno-sealed-v1".utf8) + context, outputByteCount: 32)
    }
}

/// Short code derived from a public key, shown on both devices during a join so people can compare
/// them (protects against a request injected by someone else).
public enum SafetyCode {
    public static func code(for publicKey: Data) -> String {
        let digest = SHA256.hash(data: Data("talareno-safety-v1".utf8) + publicKey)
        let number = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let text = String(format: "%06u", number)
        return text.prefix(3) + " " + text.suffix(3)
    }
}
