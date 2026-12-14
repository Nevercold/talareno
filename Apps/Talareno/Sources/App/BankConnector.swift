// SPDX-License-Identifier: MPL-2.0

import AuthenticationServices
import Banking
import Foundation
import Importing
import Observation
import Storage
import SwiftUI

/// Enable Banking "direct mode" in the app: login round trip, session bookkeeping and refreshes.
///
/// The login finishes on one of two paths (docs/architecture.md):
/// - inside `ASWebAuthenticationSession` (normal case), or
/// - as a Universal Link via `onOpenURL` when the bank switched to its own app for SCA and the
///   redirect ended in Safari. Both call `complete(callbackURL:)`.
@MainActor
@Observable
final class BankConnector {
    /// Static page in the wltr.digital wiki (`public/talareno/eb/callback`). No trailing slash: the server
    /// redirects slash URLs and would drop the query string.
    static let redirectURL = URL(string: "https://wltr.digital/talareno/eb/callback")!

    /// A linked bank session (no secrets: uids are useless without the signing key).
    struct Link: Codable, Hashable, Identifiable {
        var id: String { sessionID }
        let sessionID: String
        let bankName: String
        let validUntil: Date?
        let accountUIDs: [String]
        let targetAccountID: UUID
        var lastFetch: Date?
        var budget: FetchBudget
    }

    private struct Pending: Codable {
        let authorization: PendingAuthorization
        let targetAccountID: UUID
    }

    private(set) var links: [Link] = []
    private(set) var isWorking = false
    var status: String?

    private let keyStore = SigningKeyStore()
    private weak var model: AppModel?
    private let defaults = UserDefaults.standard

    init(model: AppModel) {
        self.model = model
        links = (defaults.data(forKey: "ebLinks")).flatMap { try? JSONDecoder().decode([Link].self, from: $0) } ?? []
    }

    var applicationID: String {
        get { defaults.string(forKey: "ebApplicationID") ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "ebApplicationID") }
    }

    var isConfigured: Bool { (try? keyStore.load()) != nil && !applicationID.isEmpty }

    func client() throws -> EnableBankingClient {
        guard var key = try keyStore.load(), !applicationID.isEmpty else { throw BankingError.keyNotFound }
        key.applicationID = applicationID
        return EnableBankingClient(key: key)
    }

    // MARK: Login

    /// Starts the login and waits for the redirect inside the web authentication session.
    func connect(bank: ASPSP, into accountID: UUID, using session: WebAuthenticationSession) async {
        await run {
            let client = try client()
            let pending = Pending(authorization: try PendingAuthorization(bankName: bank.name, country: bank.country), targetAccountID: accountID)
            savePending(pending)
            let validity = TimeInterval(bank.maximumConsentValidity ?? 90 * 86_400)
            let auth = try await client.startAuthorization(
                bank: bank, validUntil: Date().addingTimeInterval(validity),
                redirectURL: Self.redirectURL, state: pending.authorization.state, context: .background
            )
            let callback = try await session.authenticate(
                using: auth.url,
                callback: .https(host: Self.redirectURL.host()!, path: Self.redirectURL.path()),
                additionalHeaderFields: [:]
            )
            try await finish(callbackURL: callback)
        }
    }

    /// Universal Link path. Returns `true` if the URL was a bank callback.
    @discardableResult
    func handle(openURL url: URL) -> Bool {
        guard url.host() == Self.redirectURL.host(), url.path().hasPrefix(Self.redirectURL.path()) else { return false }
        Task { await run { try await finish(callbackURL: url) } }
        return true
    }

    private func finish(callbackURL: URL) async throws {
        guard let pending = loadPending() else { throw BankingError.stateMismatch }
        let code = try AuthorizationCallback.code(from: callbackURL, expectedRedirect: Self.redirectURL, pending: pending.authorization)
        clearPending() // single use
        let client = try client()
        let session = try await client.createSession(code: code, context: .background)
        guard !session.accounts.isEmpty else {
            status = String(localized: "Die Bank hat keine Konten geliefert. Prüfe, ob du das Konto im Enable Banking Control Panel verknüpft hast.")
            return
        }
        let validUntil = session.access?.validUntil.flatMap { try? Date($0, strategy: .iso8601) }
        var link = Link(
            sessionID: session.sessionID, bankName: pending.authorization.bankName, validUntil: validUntil,
            accountUIDs: session.accounts.map(\.uid), targetAccountID: pending.targetAccountID, lastFetch: nil, budget: FetchBudget()
        )
        let inserted = try await fetch(&link, client: client, days: 90)
        links.removeAll { $0.targetAccountID == link.targetAccountID }
        links.append(link)
        saveLinks()
        status = String(localized: "\(inserted) Umsätze von \(link.bankName) importiert.")
        model?.show(verbatim: status!)
    }

    // MARK: Refresh

    /// Fetches new transactions for all links, respecting the unattended-fetch budget.
    func refreshAll(userInitiated: Bool) async {
        guard !links.isEmpty, !isWorking, let client = try? client() else { return }
        isWorking = true
        defer { isWorking = false }
        var total = 0
        for index in links.indices {
            var link = links[index]
            if let validUntil = link.validUntil, validUntil < Date() {
                model?.show("Die Freigabe für \(link.bankName) ist abgelaufen. Verbinde die Bank in den Einstellungen erneut.", isError: true)
                continue
            }
            guard userInitiated || link.budget.canFetchInBackground(on: Date()) else { continue }
            do {
                total += try await fetch(&link, client: client, days: 14)
            } catch BankingError.rateLimited(let retryAfter) {
                link.budget.recordRateLimit(until: retryAfter)
            } catch BankingError.sessionExpired {
                model?.show("Die Freigabe für \(link.bankName) ist abgelaufen. Verbinde die Bank erneut.", isError: true)
            } catch {
                model?.show("Abruf bei \(link.bankName) fehlgeschlagen: \(Self.describe(error))", isError: true)
            }
            links[index] = link
        }
        saveLinks()
        if userInitiated || total > 0 {
            model?.show(total == 0 ? "Keine neuen Umsätze." : "\(total) neue Umsätze abgerufen.")
        }
    }

    func disconnect(_ link: Link) async {
        if let client = try? client() { try? await client.deleteSession(id: link.sessionID) }
        links.removeAll { $0.id == link.id }
        saveLinks()
    }

    /// Days until the earliest consent expires, for a reminder.
    var daysUntilConsentExpiry: Int? {
        links.compactMap(\.validUntil).min().map { Calendar.current.dateComponents([.day], from: Date(), to: $0).day ?? 0 }
    }

    private func fetch(_ link: inout Link, client: EnableBankingClient, days: Int) async throws -> Int {
        let from = Calendar.current.date(byAdding: .day, value: -days, to: link.lastFetch ?? Date())
        var imported: [ImportedTransaction] = []
        for uid in link.accountUIDs {
            imported += try await client.transactions(accountUID: uid, from: from, context: .background).map { try $0.importedTransaction() }
        }
        link.budget.recordBackgroundFetch(on: Date())
        link.lastFetch = Date()
        return try model?.importFromBank(imported, into: link.targetAccountID).inserted ?? 0
    }

    // MARK: Persistence & helpers

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        let started = Date()
        do {
            try await work()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // The system also reports "cancelled" when it refuses to show the sheet at all, e.g. while
            // the https callback domain is not yet confirmed for this app (webcredentials).
            status = Date().timeIntervalSince(started) < 3
                ? String(localized: "Das Anmeldefenster konnte nicht geöffnet werden. Die Verknüpfung mit wltr.digital ist auf diesem Gerät noch nicht bestätigt – versuch es später erneut.")
                : String(localized: "Anmeldung abgebrochen.")
        } catch {
            status = Self.describe(error)
        }
    }

    private func saveLinks() {
        defaults.set(try? JSONEncoder().encode(links), forKey: "ebLinks")
    }

    private func savePending(_ pending: Pending) {
        defaults.set(try? JSONEncoder().encode(pending), forKey: "ebPending")
    }

    private func loadPending() -> Pending? {
        defaults.data(forKey: "ebPending").flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }

    private func clearPending() {
        defaults.removeObject(forKey: "ebPending")
    }

    static func describe(_ error: any Error) -> String {
        guard let error = error as? BankingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound: return String(localized: "Erzeuge zuerst einen Schlüssel und trage die Application-ID ein.")
        case .rateLimited: return String(localized: "Die Bank erlaubt nur wenige Abrufe pro Tag. Versuche es in ein paar Stunden erneut.")
        case .sessionExpired: return String(localized: "Die Freigabe ist abgelaufen. Verbinde die Bank erneut.")
        case let .authorizationDenied(reason): return String(localized: "Die Bank hat die Freigabe abgelehnt: \(reason)")
        case .stateMismatch, .invalidCallback: return String(localized: "Die Rückmeldung der Bank war ungültig oder zu alt. Starte die Verbindung erneut.")
        case let .http(status, code, message):
            let detail = message ?? String(localized: "ohne Details")
            let suffix = code.map { " (\($0))" } ?? ""
            return String(localized: "Enable Banking meldet Fehler \(status)\(suffix): \(detail)")
        default: return String(localized: "Verbindung fehlgeschlagen (\(String(describing: error))).")
        }
    }
}
