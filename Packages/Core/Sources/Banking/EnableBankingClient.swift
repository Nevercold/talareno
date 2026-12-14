// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Transport abstraction so the client can be tested without network access.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BankingError.invalidResponse }
        return (data, http)
    }
}

/// Whether the user is actively using the app during a request.
///
/// Banks allow only ~4 unattended fetches per day. Enable Banking expects PSU headers for
/// user-triggered requests (all of them or none) and none for background fetches.
public enum FetchContext: Sendable, Equatable {
    case userPresent(ipAddress: String, userAgent: String)
    case background
}

/// Client for the Enable Banking API in "direct mode": the app signs its own JWTs with the
/// user's key and talks to the API without any server in between (docs/architecture.md).
public struct EnableBankingClient: Sendable {
    public static let productionBaseURL = URL(string: "https://api.enablebanking.com")!

    let key: SigningKey
    let transport: any HTTPTransport
    let baseURL: URL
    let now: @Sendable () -> Date

    public init(key: SigningKey, transport: any HTTPTransport = URLSessionTransport(), baseURL: URL = productionBaseURL, now: @escaping @Sendable () -> Date = Date.init) {
        self.key = key
        self.transport = transport
        self.baseURL = baseURL
        self.now = now
    }

    // MARK: Endpoints

    public func banks(country: String) async throws -> [ASPSP] {
        let list: ASPSPList = try await get("aspsps", query: [URLQueryItem(name: "country", value: country)], context: .background)
        return list.aspsps
    }

    /// Starts the bank login. Open `response.url` in `ASWebAuthenticationSession`.
    public func startAuthorization(bank: ASPSP, validUntil: Date, redirectURL: URL, state: String, context: FetchContext) async throws -> AuthResponse {
        let body = AuthRequest(
            access: .init(validUntil: Self.timestamp(validUntil)),
            aspsp: .init(name: bank.name, country: bank.country),
            state: state,
            redirectURL: redirectURL.absoluteString,
            psuType: "personal"
        )
        return try await send("auth", method: "POST", body: body, context: context)
    }

    /// Exchanges the code from the redirect for a session with the authorised accounts.
    public func createSession(code: String, context: FetchContext) async throws -> SessionResponse {
        try await send("sessions", method: "POST", body: SessionRequest(code: code), context: context)
    }

    public func deleteSession(id: String) async throws {
        let _: EmptyResponse = try await send("sessions/\(Self.escape(id))", method: "DELETE", body: Optional<SessionRequest>.none, context: .background)
    }

    /// Name, IBAN and stable hash of one account of a session (for links made before accounts were split).
    public func accountDetails(uid: String, context: FetchContext) async throws -> SessionAccount {
        let d: AccountDetailsResponse = try await get("accounts/\(Self.escape(uid))/details", context: context)
        return SessionAccount(uid: uid, accountID: d.accountID, name: d.name, currency: d.currency, product: d.product,
                              details: d.details, cashAccountType: d.cashAccountType, identificationHash: d.identificationHash)
    }

    public func balances(accountUID: String, context: FetchContext) async throws -> [Balance] {
        let list: BalanceList = try await get("accounts/\(Self.escape(accountUID))/balances", context: context)
        return list.balances
    }

    /// Fetches all transactions since `from`, following continuation keys (bounded).
    public func transactions(accountUID: String, from: Date?, context: FetchContext, maxPages: Int = 50) async throws -> [BankTransaction] {
        var all: [BankTransaction] = []
        var continuation: String?
        for _ in 0..<maxPages {
            var query: [URLQueryItem] = []
            if let from { query.append(URLQueryItem(name: "date_from", value: Self.day(from))) }
            if let continuation { query.append(URLQueryItem(name: "continuation_key", value: continuation)) }
            let page: TransactionPage = try await get("accounts/\(Self.escape(accountUID))/transactions", query: query, context: context)
            all += page.transactions
            guard let next = page.continuationKey, !next.isEmpty else { return all }
            continuation = next
        }
        return all
    }

    // MARK: Plumbing

    private struct EmptyResponse: Decodable {}

    private func get<Response: Decodable>(_ path: String, query: [URLQueryItem] = [], context: FetchContext) async throws -> Response {
        try await send(path, method: "GET", query: query, body: Optional<SessionRequest>.none, context: context)
    }

    private func send<Body: Encodable, Response: Decodable>(_ path: String, method: String, query: [URLQueryItem] = [], body: Body?, context: FetchContext) async throws -> Response {
        // `path` segments are already percent-escaped (see `escape`), so set the encoded path directly.
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        var basePath = components?.percentEncodedPath ?? ""
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components?.percentEncodedPath = basePath + "/" + path
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw BankingError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(try JWT.make(key: key, now: now()))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        if case let .userPresent(ip, userAgent) = context {
            request.setValue(ip, forHTTPHeaderField: "Psu-Ip-Address")
            request.setValue(userAgent, forHTTPHeaderField: "Psu-User-Agent")
        }

        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw mapError(status: response.statusCode, data: data)
        }
        if Response.self == EmptyResponse.self, data.isEmpty { return EmptyResponse() as! Response }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw BankingError.invalidResponse
        }
    }

    func mapError(status: Int, data: Data) -> BankingError {
        let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
        let code = body?.error
        if status == 429 || code == "ASPSP_RATE_LIMIT_EXCEEDED" {
            // Enable Banking FAQ: continue fetching after 6 hours.
            return .rateLimited(retryAfter: now().addingTimeInterval(6 * 3600))
        }
        if code == "EXPIRED_SESSION" || code == "SESSION_DOES_NOT_EXIST" || code == "CLOSED_SESSION" {
            return .sessionExpired
        }
        return .http(status: status, code: code, message: body?.message ?? body?.detail)
    }

    static func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? component
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon))
    }

    static func day(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }
}
