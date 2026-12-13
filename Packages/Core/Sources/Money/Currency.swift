// SPDX-License-Identifier: MPL-2.0

import Foundation

/// An ISO 4217 currency with its number of minor units (EUR → 2, JPY → 0, KWD → 3).
public struct Currency: Hashable, Sendable, Codable, CustomStringConvertible {
    /// Upper-case ISO 4217 alphabetic code, e.g. `"EUR"`.
    public let code: String
    /// Number of digits after the decimal separator.
    public let minorUnitDigits: Int

    /// Creates a currency from an ISO 4217 code. Returns `nil` for codes the system does not know.
    public init?(code: String) {
        let normalized = code.uppercased()
        guard normalized.count == 3,
              normalized.allSatisfy({ $0.isASCII && $0.isLetter }),
              Self.knownCodes.contains(normalized)
        else { return nil }
        self.code = normalized
        self.minorUnitDigits = Self.minorUnitDigits(for: normalized)
    }

    public var description: String { code }

    /// Factor between major and minor units (10^digits).
    public var minorUnitFactor: Int64 {
        var factor: Int64 = 1
        for _ in 0..<minorUnitDigits { factor *= 10 }
        return factor
    }

    public static let eur = Currency(code: "EUR")!
    public static let usd = Currency(code: "USD")!
    public static let chf = Currency(code: "CHF")!
    public static let gbp = Currency(code: "GBP")!

    // MARK: Codable – stored as the plain code so persisted data stays readable and stable.

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let code = try container.decode(String.self)
        guard let currency = Currency(code: code) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown currency code \(code)")
        }
        self = currency
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }

    // MARK: ISO 4217 data

    private static let knownCodes: Set<String> = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    /// ISO 4217 minor units. Default is 2; the listed codes differ.
    private static func minorUnitDigits(for code: String) -> Int {
        switch code {
        case "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG",
             "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF":
            return 0
        case "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND":
            return 3
        case "CLF", "UYW":
            return 4
        default:
            return 2
        }
    }
}
