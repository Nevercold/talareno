// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Creates the short-lived RS256 JWT that authenticates every Enable Banking API call.
///
/// Header `{"typ":"JWT","alg":"RS256","kid":<application id>}`,
/// body `{"iss":"enablebanking.com","aud":"api.enablebanking.com","iat":…,"exp":…}`.
/// Enable Banking rejects lifetimes above 24 h; we use at most 1 h (docs/architecture.md).
public enum JWT {
    public static let maximumLifetime: TimeInterval = 3600

    public static func make(key: SigningKey, now: Date = Date(), lifetime: TimeInterval = maximumLifetime) throws -> String {
        guard let applicationID = key.applicationID, !applicationID.isEmpty else { throw BankingError.keyNotFound }
        let issuedAt = Int(now.timeIntervalSince1970)
        let expires = issuedAt + Int(min(lifetime, maximumLifetime))

        let header = try encode(["typ": "JWT", "alg": "RS256", "kid": applicationID])
        let body = try encode(["iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": issuedAt, "exp": expires] as [String: any Encodable & Sendable])
        let signingInput = header + "." + body
        let signature = try key.sign(Data(signingInput.utf8))
        return signingInput + "." + base64URL(signature)
    }

    static func encode(_ object: [String: any Encodable & Sendable]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(object.mapValues { AnyEncodable($0) })
        return base64URL(data)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
}
