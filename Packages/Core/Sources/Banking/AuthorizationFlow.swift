// SPDX-License-Identifier: MPL-2.0

import Foundation
import Security

/// Bank login round trip: random `state`, strict validation of the redirect, single use.
///
/// The redirect arrives either inside `ASWebAuthenticationSession` or – when the bank switched
/// to its own app for SCA – as a Universal Link via `onOpenURL`. Both paths go through
/// `handleCallback`, which only accepts the expected host/path and the pending state.
public struct PendingAuthorization: Codable, Hashable, Sendable {
    public let state: String
    public let bankName: String
    public let country: String
    public let createdAt: Date

    public init(bankName: String, country: String, createdAt: Date = Date()) throws {
        self.state = try Self.randomState()
        self.bankName = bankName
        self.country = country
        self.createdAt = createdAt
    }

    /// Pending logins older than this are rejected.
    public static let maximumAge: TimeInterval = 15 * 60

    static func randomState() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw BankingError.keyGenerationFailed("random state")
        }
        return JWT.base64URL(Data(bytes))
    }
}

public enum AuthorizationCallback {
    /// Validates the redirect URL and returns the authorisation code.
    public static func code(from url: URL, expectedRedirect: URL, pending: PendingAuthorization, now: Date = Date()) throws -> String {
        guard url.scheme == "https",
              url.host() == expectedRedirect.host(),
              url.path() == expectedRedirect.path()
        else { throw BankingError.invalidCallback }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard let state = value("state"), constantTimeEquals(state, pending.state) else { throw BankingError.stateMismatch }
        guard now.timeIntervalSince(pending.createdAt) <= PendingAuthorization.maximumAge else { throw BankingError.stateMismatch }

        if let error = value("error") {
            throw BankingError.authorizationDenied(value("error_description") ?? error)
        }
        guard let code = value("code"), !code.isEmpty, code.count <= 2048 else { throw BankingError.invalidCallback }
        return code
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Tracks unattended fetches per account and day (banks typically allow 4) and the back-off
/// after a rate-limit response.
public struct FetchBudget: Codable, Hashable, Sendable {
    public static let unattendedFetchesPerDay = 4

    var countsByDay: [String: Int] = [:]
    public private(set) var blockedUntil: Date?

    public init() {}

    public func canFetchInBackground(on date: Date, calendar: Calendar = .current) -> Bool {
        if let blockedUntil, date < blockedUntil { return false }
        return countsByDay[Self.key(date, calendar), default: 0] < Self.unattendedFetchesPerDay
    }

    public mutating func recordBackgroundFetch(on date: Date, calendar: Calendar = .current) {
        let key = Self.key(date, calendar)
        countsByDay = countsByDay.filter { $0.key == key } // keep only today
        countsByDay[key, default: 0] += 1
    }

    public mutating func recordRateLimit(until date: Date) {
        blockedUntil = date
    }

    static func key(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
