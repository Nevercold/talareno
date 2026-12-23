// SPDX-License-Identifier: MPL-2.0

import AuthenticationServices
import Banking
import Foundation
import Importing
import Money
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
    /// Every bank account of the session imports into its own Talareno account (`accounts`, uid → account).
    struct Link: Codable, Hashable, Identifiable {
        var id: String { sessionID }
        let sessionID: String
        let bankName: String
        let validUntil: Date?
        let accountUIDs: [String]
        var accounts: [String: UUID]?
        /// Links made before accounts were split imported everything into this one account.
        var targetAccountID: UUID?
        var lastFetch: Date?
        var budget: FetchBudget

        var accountIDs: [UUID] { accountUIDs.compactMap { accounts?[$0] } }
        var needsSplit: Bool { accounts == nil }
    }

    private struct Pending: Codable {
        let authorization: PendingAuthorization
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
    func connect(bank: ASPSP, using session: WebAuthenticationSession) async {
        await run {
            let client = try client()
            let pending = Pending(authorization: try PendingAuthorization(bankName: bank.name, country: bank.country))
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
        let bankName = pending.authorization.bankName
        // A reconnect replaces the old session of this bank; a merged legacy account is split up.
        let previous = links.filter { $0.bankName == bankName && $0.needsSplit }
        var link = Link(
            sessionID: session.sessionID, bankName: bankName, validUntil: validUntil,
            accountUIDs: session.accounts.map(\.uid), accounts: nil,
            targetAccountID: previous.compactMap(\.targetAccountID).first, lastFetch: nil, budget: FetchBudget()
        )
        link.accounts = try resolveAccounts(session.accounts, bankName: bankName, legacy: link.targetAccountID)
        link.targetAccountID = nil
        let inserted = try await fetch(&link, client: client, days: 90, legacy: previous.compactMap(\.targetAccountID).first)
        // Replace earlier sessions that covered the same accounts (a second login at the same bank stays).
        let newAccounts = Set(link.accountIDs)
        let replaced = Set(previous.map(\.sessionID))
        links.removeAll { replaced.contains($0.sessionID) || !newAccounts.isDisjoint(with: $0.accountIDs) }
        links.append(link)
        saveLinks()
        let count = session.accounts.count
        status = count == 1
            ? String(localized: "\(inserted) Umsätze von \(bankName) importiert.")
            : String(localized: "\(count) Konten von \(bankName) verbunden, \(inserted) Umsätze importiert.")
        model?.show(verbatim: status!)
    }

    /// Finds or creates one Talareno account per bank account: by stable hash, then IBAN; the first
    /// unmatched account of a legacy (merged) link keeps the old account so its history stays put.
    private func resolveAccounts(_ bankAccounts: [SessionAccount], bankName: String, legacy: UUID?) throws -> [String: UUID] {
        guard let model else { return [:] }
        var result: [String: UUID] = [:]
        var legacy = legacy.flatMap { id in model.accounts.contains { $0.id == id } ? id : nil }
        let names = bankAccounts.map { $0.displayName ?? bankName }
        for (index, bankAccount) in bankAccounts.enumerated() {
            var account: Account
            if let existing = try model.database.account(identificationHash: bankAccount.identificationHash, iban: bankAccount.accountID?.iban) {
                account = existing
            } else if let id = legacy, var existing = model.account(id) {
                legacy = nil
                if existing.name == bankName, let name = bankAccount.displayName { existing.name = name }
                account = existing
            } else {
                var name = names[index]
                if names.filter({ $0 == name }).count > 1, let suffix = bankAccount.ibanSuffix { name += " ··\(suffix)" }
                account = Account(
                    name: name, kind: Self.kind(of: bankAccount),
                    currency: bankAccount.currency.flatMap(Currency.init(code:)) ?? .eur,
                    iban: bankAccount.accountID?.iban, bankName: bankName
                )
            }
            if account.bankIdentificationHash == nil { account.bankIdentificationHash = bankAccount.identificationHash }
            if account.iban == nil, let iban = bankAccount.accountID?.iban { account.iban = IBAN.normalize(iban) }
            if account.bankName == nil { account.bankName = bankName }
            try model.database.save(account)
            result[bankAccount.uid] = account.id
        }
        model.refresh()
        return result
    }

    private static func kind(of account: SessionAccount) -> Account.Kind {
        switch account.cashAccountType?.uppercased() {
        case "SVGS", "MOMA": return .savings
        case "CARD": return .creditCard
        case "LOAN", "MGLD": return .loan
        default:
            let text = (account.displayName ?? "").lowercased()
            if ["tagesgeld", "sparkonto", "sparbuch", "saving", "space"].contains(where: text.contains) { return .savings }
            if ["kredit", "credit"].contains(where: text.contains) { return .creditCard }
            return .checking
        }
    }

    /// Links made before accounts were split: look up each account's details once and split the history.
    private func split(_ link: inout Link, client: EnableBankingClient) async throws {
        var bankAccounts: [SessionAccount] = []
        for uid in link.accountUIDs {
            bankAccounts.append(try await client.accountDetails(uid: uid, context: .background))
        }
        link.accounts = try resolveAccounts(bankAccounts, bankName: link.bankName, legacy: link.targetAccountID)
    }

    // MARK: Refresh

    /// Fetches new transactions for all links, respecting the unattended-fetch budget.
    func refreshAll(userInitiated: Bool) async {
        guard !links.isEmpty else { return }
        guard !isWorking else {
            if userInitiated { report(String(localized: "Ein Abruf läuft bereits."), isError: false) }
            return
        }
        let client: EnableBankingClient
        do { client = try self.client() } catch {
            if userInitiated { report(Self.describe(error), isError: true) }
            return
        }
        isWorking = true
        defer { isWorking = false }
        var total = 0
        var problems: [String] = []
        for index in links.indices {
            var link = links[index]
            if let validUntil = link.validUntil, validUntil < Date() {
                problems.append(String(localized: "Die Freigabe für \(link.bankName) ist abgelaufen. Verbinde die Bank erneut."))
                continue
            }
            guard userInitiated || link.budget.canFetchInBackground(on: Date()) else { continue }
            do {
                if link.needsSplit { try await split(&link, client: client) }
                if let accounts = link.accounts, let model, try model.database.existingAccountIDs(among: accounts.values).isEmpty {
                    problems.append(String(localized: "Die Konten von \(link.bankName) wurden in Talareno gelöscht. Verbinde die Bank erneut, um wieder Umsätze abzurufen."))
                    continue
                }
                let legacy = link.targetAccountID
                total += try await fetch(&link, client: client, days: legacy == nil ? 14 : 90, legacy: legacy)
                link.targetAccountID = nil
            } catch BankingError.rateLimited(let retryAfter) {
                link.budget.recordRateLimit(until: retryAfter)
                let time = retryAfter.formatted(date: Calendar.current.isDateInToday(retryAfter) ? .omitted : .abbreviated, time: .shortened)
                problems.append(String(localized: "\(link.bankName) erlaubt nur wenige Abrufe pro Tag. Versuch es ab \(time) wieder."))
            } catch BankingError.sessionExpired {
                problems.append(String(localized: "Die Freigabe für \(link.bankName) ist abgelaufen. Verbinde die Bank erneut."))
            } catch {
                problems.append(String(localized: "Abruf bei \(link.bankName) fehlgeschlagen: \(Self.describe(error))"))
            }
            links[index] = link
        }
        saveLinks()
        if !problems.isEmpty {
            report(problems.joined(separator: "\n"), isError: true)
        } else if userInitiated || total > 0 {
            report(total == 0 ? String(localized: "Keine neuen Umsätze.") : String(localized: "\(total) neue Umsätze abgerufen."), isError: false)
        }
    }

    /// Shown in the bank settings (where the banner is hidden behind the sheet) and as a banner.
    private func report(_ text: String, isError: Bool) {
        status = text
        model?.show(verbatim: text, isError: isError)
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

    /// Imports each bank account into its own Talareno account. With `legacy`, bookings that were merged
    /// into that account are first moved to the account they belong to (keeping categories and receipts).
    /// Accounts deleted in Talareno are skipped; they come back only when the bank is connected again.
    private func fetch(_ link: inout Link, client: EnableBankingClient, days: Int, legacy: UUID? = nil) async throws -> Int {
        guard let model, let accounts = link.accounts else { return 0 }
        let from = Calendar.current.date(byAdding: .day, value: -days, to: link.lastFetch ?? Date())
        var batches: [(UUID, [ImportedTransaction])] = []
        let linked = try model.database.existingAccountIDs(among: accounts.values)
        for uid in link.accountUIDs {
            guard let accountID = accounts[uid], linked.contains(accountID) else { continue }
            let imported = try await client.transactions(accountUID: uid, from: from, context: .background).map { try $0.importedTransaction() }
            batches.append((accountID, imported))
        }
        // Check again: an account may have been deleted while the requests were running.
        let existing = try model.database.existingAccountIDs(among: linked)
        batches.removeAll { !existing.contains($0.0) }
        if let legacy {
            for (accountID, imported) in batches {
                try model.database.reassignTransactions(fingerprints: Set(imported.map(\.fingerprint)), from: legacy, to: accountID)
            }
        }
        link.budget.recordBackgroundFetch(on: Date())
        var inserted = 0
        for (accountID, imported) in batches {
            inserted += try model.importFromBank(imported, into: accountID).inserted
        }
        // Only after everything is stored, so a failed import is fetched again from the same date.
        link.lastFetch = Date()
        // Match the bank's balance: history before the import window is in the opening balance.
        // A failed balance call (rate limit, bank without balances) keeps the previous value.
        var aligned = false
        for uid in link.accountUIDs {
            guard let accountID = accounts[uid], existing.contains(accountID),
                  let balances = try? await client.balances(accountUID: uid, context: .background),
                  let money = Balance.booked(in: balances)?.money
            else { continue }
            aligned = (try? model.database.alignBalance(accountID: accountID, to: money)) == true || aligned
        }
        if aligned { model.accountsDidChange() }
        return inserted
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
        if let code = AppDatabase.databaseErrorCode(error) {
            return String(localized: "Die Umsätze konnten nicht gespeichert werden (Datenbankfehler \(code)).")
        }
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
