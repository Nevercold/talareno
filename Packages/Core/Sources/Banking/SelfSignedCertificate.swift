// SPDX-License-Identifier: MPL-2.0

import Foundation
import Security

/// Builds the self-signed X.509 certificate the user uploads when registering their
/// Enable Banking application. Only the public key leaves the device.
public enum SelfSignedCertificate {
    private static let rsaEncryption: [UInt64] = [1, 2, 840, 113_549, 1, 1, 1]
    private static let sha256WithRSAEncryption: [UInt64] = [1, 2, 840, 113_549, 1, 1, 11]
    private static let commonName: [UInt64] = [2, 5, 4, 3]

    /// DER-encoded certificate.
    public static func make(for key: SigningKey, commonName name: String = "Talareno Enable Banking", validFrom: Date = Date(), validityYears: Int = 10) throws -> Data {
        let publicKey = try key.publicKey
        var error: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw BankingError.publicKeyUnavailable
        }

        let algorithm = DER.sequence([DER.objectIdentifier(sha256WithRSAEncryption), DER.null])
        let distinguishedName = DER.sequence([
            DER.set([DER.sequence([DER.objectIdentifier(commonName), DER.utf8String(name)])]),
        ])
        let notBefore = validFrom.addingTimeInterval(-300)
        let notAfter = Calendar(identifier: .gregorian).date(byAdding: .year, value: validityYears, to: validFrom) ?? validFrom
        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess else {
            throw BankingError.keyGenerationFailed("random serial")
        }
        serial[0] &= 0x7F // positive

        let subjectPublicKeyInfo = DER.sequence([
            DER.sequence([DER.objectIdentifier(rsaEncryption), DER.null]),
            DER.bitString(Array(pkcs1)),
        ])

        let tbs = DER.sequence([
            DER.explicit(0, DER.integer(2)), // v3
            DER.integer(serial),
            algorithm,
            distinguishedName,
            DER.sequence([DER.time(notBefore), DER.time(notAfter)]),
            distinguishedName,
            subjectPublicKeyInfo,
        ])

        let signature = try key.sign(Data(tbs))
        return Data(DER.sequence([tbs, algorithm, DER.bitString(Array(signature))]))
    }

    /// PEM text (`-----BEGIN CERTIFICATE-----`) for sharing or copying.
    public static func pem(_ der: Data) -> String {
        let base64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(base64)\n-----END CERTIFICATE-----\n"
    }
}
