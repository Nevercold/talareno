// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import Encryption

@Suite struct MemberIdentityTests {
    let context = Data("group/key".utf8)

    @Test func identityIsStableAcrossDevicesSharingTheSeed() throws {
        let store = InMemoryKeyStore()
        let first = try MemberIdentity.loadOrCreate(in: store)
        let second = try MemberIdentity.loadOrCreate(in: store)
        #expect(first.publicKey == second.publicKey)
        #expect(first.signingPublicKey == second.signingPublicKey)
        #expect(first.publicKey != first.signingPublicKey) // independent derived keys
    }

    @Test func onlyTheRecipientOpensTheEnvelope() throws {
        let alice = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let mallory = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let key = ContentKey()
        let envelope = try KeyEnvelope.seal(key, to: alice.publicKey, context: context)

        let opened = try envelope.open(with: alice, context: context)
        #expect(opened.id == key.id)
        #expect(opened.rawRepresentation == key.rawRepresentation)
        #expect(throws: EncryptionError.self) { try envelope.open(with: mallory, context: context) }
    }

    @Test func envelopeIsBoundToItsContext() throws {
        let alice = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let envelope = try KeyEnvelope.seal(ContentKey(), to: alice.publicKey, context: context)
        #expect(throws: EncryptionError.authenticationFailed) { try envelope.open(with: alice, context: Data("other/group".utf8)) }
    }

    @Test func tamperedEnvelopeFails() throws {
        let alice = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let envelope = try KeyEnvelope.seal(ContentKey(), to: alice.publicKey, context: context)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as! [String: String]
        var sealed = Data(base64Encoded: json["sealed"]!)!
        sealed[sealed.count - 1] ^= 1
        json["sealed"] = sealed.base64EncodedString()
        let tampered = try JSONDecoder().decode(KeyEnvelope.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: EncryptionError.authenticationFailed) { try tampered.open(with: alice, context: context) }
    }

    @Test func signaturesVerifyOnlyForTheSignerAndContent() throws {
        let owner = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let other = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let content = Data("rotation".utf8)
        let signature = try owner.sign(content)
        #expect(MemberIdentity.verify(signature, of: content, signer: owner.signingPublicKey))
        #expect(!MemberIdentity.verify(signature, of: content, signer: other.signingPublicKey))
        #expect(!MemberIdentity.verify(signature, of: Data("rotatioN".utf8), signer: owner.signingPublicKey))
        #expect(!MemberIdentity.verify(signature, of: content, signer: Data(count: 5)))
    }
}

@Suite struct PublicKeySealTests {
    @Test func roundTripAndRecipientOnly() throws {
        let owner = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let other = try MemberIdentity.loadOrCreate(in: InMemoryKeyStore())
        let context = Data("join".utf8)
        let sealed = try PublicKeySeal.seal(Data("Anna".utf8), to: owner.publicKey, context: context)
        #expect(try PublicKeySeal.open(sealed, with: owner, context: context) == Data("Anna".utf8))
        #expect(throws: EncryptionError.authenticationFailed) { try PublicKeySeal.open(sealed, with: other, context: context) }
        #expect(throws: EncryptionError.authenticationFailed) { try PublicKeySeal.open(sealed, with: owner, context: Data("x".utf8)) }
        #expect(throws: EncryptionError.malformedCiphertext) { try PublicKeySeal.open(Data(count: 10), with: owner, context: context) }
    }

    @Test func safetyCodeIsStableAndKeyDependent() {
        let a = SafetyCode.code(for: Data(repeating: 1, count: 32))
        #expect(a == SafetyCode.code(for: Data(repeating: 1, count: 32)))
        #expect(a != SafetyCode.code(for: Data(repeating: 2, count: 32)))
        #expect(a.count == 7)
    }
}
