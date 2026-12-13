// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Security
import Testing
@testable import Banking

/// Records requests and replies with canned responses.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = lock.withLock {
            requests.append(request)
            return responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

@Suite struct CertificateAndJWTTests {
    @Test func certificateIsValidX509SignedByKey() throws {
        let key = try SigningKey.ephemeral()
        let der = try SelfSignedCertificate.make(for: key)

        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData), "DER must parse as X.509")
        #expect(SecCertificateCopySubjectSummary(certificate) as String? == "Talareno Enable Banking")

        // The certificate carries exactly our public key …
        let certificateKey = try #require(SecCertificateCopyKey(certificate))
        let expected = SecKeyCopyExternalRepresentation(try key.publicKey, nil) as Data?
        #expect(SecKeyCopyExternalRepresentation(certificateKey, nil) as Data? == expected)

        // … and is self-signed: trust evaluation with the certificate as its own anchor succeeds.
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
        let unwrapped = try #require(trust)
        SecTrustSetAnchorCertificates(unwrapped, [certificate] as CFArray)
        #expect(SecTrustEvaluateWithError(unwrapped, nil))

        #expect(SelfSignedCertificate.pem(der).hasPrefix("-----BEGIN CERTIFICATE-----\n"))
    }

    @Test func jwtStructureAndSignature() throws {
        var key = try SigningKey.ephemeral()
        key.applicationID = "app-123"
        let now = Date(timeIntervalSince1970: 1_765_600_000)
        let token = try JWT.make(key: key, now: now)
        let parts = token.split(separator: ".").map(String.init)
        #expect(parts.count == 3)

        let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any]
        #expect(header?["alg"] as? String == "RS256")
        #expect(header?["kid"] as? String == "app-123")

        let body = try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any]
        #expect(body?["iss"] as? String == "enablebanking.com")
        #expect(body?["aud"] as? String == "api.enablebanking.com")
        #expect(body?["iat"] as? Int == 1_765_600_000)
        #expect(body?["exp"] as? Int == 1_765_603_600)

        let verified = SecKeyVerifySignature(
            try key.publicKey, .rsaSignatureMessagePKCS1v15SHA256,
            Data((parts[0] + "." + parts[1]).utf8) as CFData, try decode(parts[2]) as CFData, nil
        )
        #expect(verified)
        #expect(!token.contains("=") && !token.contains("+") && !token.contains("/"))
    }

    @Test func jwtLifetimeIsCapped() throws {
        var key = try SigningKey.ephemeral()
        key.applicationID = "app"
        let token = try JWT.make(key: key, now: Date(timeIntervalSince1970: 0), lifetime: 86_400)
        let body = try JSONSerialization.jsonObject(with: decode(String(token.split(separator: ".")[1]))) as? [String: Any]
        #expect(body?["exp"] as? Int == 3600)
    }

    @Test func jwtRequiresApplicationID() throws {
        #expect(throws: BankingError.keyNotFound) { try JWT.make(key: try SigningKey.ephemeral()) }
    }

    @Test func derLengthAndOID() {
        #expect(DER.length(5) == [5])
        #expect(DER.length(300) == [0x82, 0x01, 0x2C])
        #expect(DER.objectIdentifier([1, 2, 840, 113_549, 1, 1, 11]) == [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])
        #expect(DER.integer([0x80]) == [0x02, 0x02, 0x00, 0x80])
    }

    private func decode(_ base64URL: String) throws -> Data {
        var text = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return try #require(Data(base64Encoded: text))
    }
}

@Suite struct ClientTests {
    func client(_ transport: MockTransport) throws -> EnableBankingClient {
        var key = try SigningKey.ephemeral()
        key.applicationID = "app-1"
        return EnableBankingClient(key: key, transport: transport, now: { Date(timeIntervalSince1970: 1_765_600_000) })
    }

    @Test func authorizationRequest() async throws {
        let transport = MockTransport([(200, #"{"url":"https://bank.example/login","authorization_id":"a1"}"#)])
        let bank = ASPSP(name: "Testbank", country: "DE", logo: nil, psuTypes: ["personal"], maximumConsentValidity: 15_552_000)
        let response = try await client(transport).startAuthorization(
            bank: bank, validUntil: Date(timeIntervalSince1970: 1_781_000_000),
            redirectURL: URL(string: "https://wltr.digital/talareno/eb/callback")!, state: "s1",
            context: .userPresent(ipAddress: "192.0.2.1", userAgent: "Talareno/1.0")
        )
        #expect(response.url.absoluteString == "https://bank.example/login")

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/auth")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
        #expect(request.value(forHTTPHeaderField: "Psu-Ip-Address") == "192.0.2.1")
        let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
        #expect(body?["redirect_url"] as? String == "https://wltr.digital/talareno/eb/callback")
        #expect(body?["state"] as? String == "s1")
        #expect((body?["aspsp"] as? [String: String])?["name"] == "Testbank")
    }

    @Test func backgroundRequestsHaveNoPSUHeaders() async throws {
        let transport = MockTransport([(200, #"{"balances":[{"balance_amount":{"currency":"EUR","amount":"12.30"},"balance_type":"CLBD"}]}"#)])
        let balances = try await client(transport).balances(accountUID: "acc 1", context: .background)
        #expect(balances.first?.balanceAmount.amount == "12.30")
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Psu-Ip-Address") == nil)
        #expect(request.value(forHTTPHeaderField: "Psu-User-Agent") == nil)
        #expect(request.url?.absoluteString.contains("acc%201") == true)
    }

    @Test func transactionsFollowContinuation() async throws {
        let page1 = #"{"transactions":[{"entry_reference":"r1","transaction_amount":{"currency":"EUR","amount":"84.00"},"credit_debit_indicator":"DBIT","status":"BOOK","booking_date":"2026-12-12","creditor":{"name":"Stadtwerke"},"creditor_account":{"iban":"DE02120300000000202051"},"remittance_information":["Strom","Dezember"]}],"continuation_key":"k2"}"#
        let page2 = #"{"transactions":[{"transaction_amount":{"currency":"EUR","amount":"3250.00"},"credit_debit_indicator":"CRDT","status":"PDNG","booking_date":"2026-12-13","debtor":{"name":"Beispiel GmbH"}}]}"#
        let transport = MockTransport([(200, page1), (200, page2)])
        let transactions = try await client(transport).transactions(accountUID: "a", from: Date(timeIntervalSince1970: 1_764_547_200), context: .background)
        #expect(transactions.count == 2)
        #expect(transport.requests[1].url?.query()?.contains("continuation_key=k2") == true)
        #expect(transport.requests[0].url?.query()?.contains("date_from=2025-12-01") == true)

        let imported = try transactions.map { try $0.importedTransaction() }
        #expect(imported[0].amount == Money(minorUnits: -8400, currency: .eur))
        #expect(imported[0].counterpartyName == "Stadtwerke")
        #expect(imported[0].purpose == "Strom Dezember")
        #expect(imported[0].bankReference == "r1")
        #expect(imported[1].amount.minorUnits == 325_000)
        #expect(imported[1].counterpartyName == "Beispiel GmbH")
        #expect(imported[1].isPending)
    }

    @Test func rateLimitMapsToBackoff() async throws {
        let transport = MockTransport([(429, #"{"code":429,"error":"ASPSP_RATE_LIMIT_EXCEEDED","message":"limit"}"#)])
        await #expect(throws: BankingError.rateLimited(retryAfter: Date(timeIntervalSince1970: 1_765_600_000 + 21_600))) {
            try await client(transport).balances(accountUID: "a", context: .background)
        }
    }

    @Test func expiredSession() async throws {
        let transport = MockTransport([(401, #"{"error":"EXPIRED_SESSION"}"#)])
        await #expect(throws: BankingError.sessionExpired) {
            try await client(transport).balances(accountUID: "a", context: .background)
        }
    }

    @Test func otherErrorsKeepDetails() async throws {
        let transport = MockTransport([(422, #"{"error":"PSU_HEADER_NOT_PROVIDED","message":"missing"}"#)])
        await #expect(throws: BankingError.http(status: 422, code: "PSU_HEADER_NOT_PROVIDED", message: "missing")) {
            try await client(transport).balances(accountUID: "a", context: .background)
        }
    }
}

@Suite struct AuthorizationCallbackTests {
    let redirect = URL(string: "https://wltr.digital/talareno/eb/callback")!

    @Test func acceptsValidCallback() throws {
        let pending = try PendingAuthorization(bankName: "Testbank", country: "DE", createdAt: Date())
        let url = URL(string: "https://wltr.digital/talareno/eb/callback?code=abc&state=\(pending.state)")!
        #expect(try AuthorizationCallback.code(from: url, expectedRedirect: redirect, pending: pending) == "abc")
    }

    @Test func rejectsWrongStateHostOrAge() throws {
        let pending = try PendingAuthorization(bankName: "Testbank", country: "DE", createdAt: Date())
        #expect(throws: BankingError.stateMismatch) {
            try AuthorizationCallback.code(from: URL(string: "https://wltr.digital/talareno/eb/callback?code=abc&state=evil")!, expectedRedirect: redirect, pending: pending)
        }
        #expect(throws: BankingError.invalidCallback) {
            try AuthorizationCallback.code(from: URL(string: "https://evil.example/talareno/eb/callback?code=abc&state=\(pending.state)")!, expectedRedirect: redirect, pending: pending)
        }
        #expect(throws: BankingError.stateMismatch) {
            try AuthorizationCallback.code(
                from: URL(string: "https://wltr.digital/talareno/eb/callback?code=abc&state=\(pending.state)")!,
                expectedRedirect: redirect, pending: pending, now: Date().addingTimeInterval(3600)
            )
        }
    }

    @Test func bankErrorIsSurfaced() throws {
        let pending = try PendingAuthorization(bankName: "Testbank", country: "DE")
        let url = URL(string: "https://wltr.digital/talareno/eb/callback?error=access_denied&error_description=Abgebrochen&state=\(pending.state)")!
        #expect(throws: BankingError.authorizationDenied("Abgebrochen")) {
            try AuthorizationCallback.code(from: url, expectedRedirect: redirect, pending: pending)
        }
    }

    @Test func statesAreRandom() throws {
        let a = try PendingAuthorization(bankName: "x", country: "DE")
        let b = try PendingAuthorization(bankName: "x", country: "DE")
        #expect(a.state != b.state)
        #expect(a.state.count >= 43)
    }
}

@Suite struct FetchBudgetTests {
    @Test func fourBackgroundFetchesPerDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let morning = Date(timeIntervalSince1970: 1_765_612_800) // 2025-12-13 09:00 Berlin
        var budget = FetchBudget()
        for _ in 0..<4 {
            #expect(budget.canFetchInBackground(on: morning, calendar: calendar))
            budget.recordBackgroundFetch(on: morning, calendar: calendar)
        }
        #expect(!budget.canFetchInBackground(on: morning, calendar: calendar))
        #expect(budget.canFetchInBackground(on: morning.addingTimeInterval(86_400), calendar: calendar))
    }

    @Test func rateLimitBlocks() {
        let now = Date()
        var budget = FetchBudget()
        budget.recordRateLimit(until: now.addingTimeInterval(3600))
        #expect(!budget.canFetchInBackground(on: now))
        #expect(budget.canFetchInBackground(on: now.addingTimeInterval(3601)))
    }
}
