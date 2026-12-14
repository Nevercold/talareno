// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Euro reference rates of the European Central Bank, parsed from its public XML files
/// (`eurofxref-hist-90d.xml`). The whole table is downloaded and every conversion happens on the
/// device, so a request never reveals which currency someone uses.
public struct ReferenceRates: Codable, Equatable, Sendable {
    /// Day (`yyyy-MM-dd`) → currency code → units of that currency per 1 EUR.
    public private(set) var days: [String: [String: Decimal]]

    public init(days: [String: [String: Decimal]] = [:]) {
        self.days = days
    }

    public enum ParseError: Error, Equatable {
        case noRates
    }

    /// Parses an ECB reference-rate file (daily or historical). External entities are never resolved.
    public static func parseECB(_ data: Data) throws -> ReferenceRates {
        let delegate = ECBParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        guard !delegate.days.isEmpty else { throw ParseError.noRates }
        return ReferenceRates(days: delegate.days)
    }

    /// Newer data wins per day.
    public func merged(with newer: ReferenceRates) -> ReferenceRates {
        ReferenceRates(days: days.merging(newer.days) { _, new in new })
    }

    /// Keeps only the most recent `count` days (the cache stays small).
    public func trimmed(toLast count: Int) -> ReferenceRates {
        let keep = Set(days.keys.sorted().suffix(count))
        return ReferenceRates(days: days.filter { keep.contains($0.key) })
    }

    public var latestDay: String? { days.keys.max() }

    /// Currencies with a rate (including EUR).
    public var currencyCodes: [String] {
        Array(Set(days.values.flatMap(\.keys)).union(["EUR"])).sorted()
    }

    /// Rate to convert `source` into `target` on `day` (`yyyy-MM-dd`): the last published day on or
    /// before it (weekends and holidays have no rates), or the newest day for dates after the table.
    /// `nil` before the table starts or for unknown currencies. Rounded to 6 decimals.
    public func rate(from source: Currency, to target: Currency, on day: String) -> (rate: Decimal, day: String)? {
        let sorted = days.keys.sorted()
        guard let first = sorted.first, day >= first,
              let used = sorted.last(where: { $0 <= day }),
              let table = days[used]
        else { return nil }
        func perEuro(_ code: String) -> Decimal? { code == "EUR" ? 1 : table[code] }
        guard let sourcePerEuro = perEuro(source.code), let targetPerEuro = perEuro(target.code), sourcePerEuro > 0 else { return nil }
        var value = targetPerEuro / sourcePerEuro
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 6, .plain)
        return (rounded, used)
    }
}

private final class ECBParserDelegate: NSObject, XMLParserDelegate {
    var days: [String: [String: Decimal]] = [:]
    private var currentDay: String?
    private static let posix = Locale(identifier: "en_US_POSIX")

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        guard elementName == "Cube" else { return }
        if let time = attributes["time"], time.count == 10 {
            currentDay = time
        } else if let day = currentDay, let code = attributes["currency"], code.count == 3,
                  let text = attributes["rate"], let rate = Decimal(string: text, locale: Self.posix), rate > 0 {
            days[day, default: [:]][code] = rate
        }
    }
}
