// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import Observation
import os

/// ECB euro reference rates for automatic currency conversion.
///
/// Privacy: the complete public table is downloaded (no currency, amount or account in the request,
/// no cookies, no cache on the shared URL cache); every conversion happens on the device.
@MainActor
@Observable
final class ExchangeRates {
    static let source = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml")!

    private(set) var rates = ReferenceRates()
    private(set) var lastUpdate: Date?
    private var isLoading = false
    private let log = Logger(subsystem: "digital.wltr.talareno", category: "rates")

    private static var cacheURL: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "reference-rates.json")
    }

    init() {
        if let url = Self.cacheURL, let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode(Cache.self, from: data) {
            rates = cached.rates
            lastUpdate = cached.updatedAt
        }
    }

    private struct Cache: Codable {
        let rates: ReferenceRates
        let updatedAt: Date
    }

    /// Currencies that can be converted automatically.
    var currencyCodes: [String] {
        let codes = rates.currencyCodes
        return codes.count > 1 ? codes : ["CHF", "CZK", "DKK", "EUR", "GBP", "HUF", "JPY", "NOK", "PLN", "SEK", "TRY", "USD"]
    }

    /// Rate for converting `source` into `target` for an expense on `date`.
    func rate(from source: Currency, to target: Currency, on date: Date) -> (rate: Decimal, day: String)? {
        rates.rate(from: source, to: target, on: Self.day(date))
    }

    /// Loads the table at most every 12 hours (the ECB publishes once per working day).
    func refreshIfNeeded() async {
        if let lastUpdate, Date().timeIntervalSince(lastUpdate) < 12 * 3600 { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 20
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(from: Self.source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000 else { return }
            let fresh = try ReferenceRates.parseECB(data)
            // Keep about a year so older expenses can still be converted automatically.
            rates = rates.merged(with: fresh).trimmed(toLast: 300)
            lastUpdate = Date()
            if let url = Self.cacheURL, let encoded = try? JSONEncoder().encode(Cache(rates: rates, updatedAt: Date())) {
                try? encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        } catch {
            log.error("Loading reference rates failed: \(String(describing: error), privacy: .public)")
        }
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func dayText(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return day }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
