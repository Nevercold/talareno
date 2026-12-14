// SPDX-License-Identifier: MPL-2.0

import Foundation
import GRDB
import Importing
import Money

/// A bank account, card, cash wallet or any other place money lives.
public struct Account: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case checking, savings, creditCard, cash, depot, loan, other
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var currencyCode: String
    public var iban: String?
    public var bankName: String?
    /// Enable Banking `identification_hash` – stable across sessions, used to re-link accounts.
    public var bankIdentificationHash: String?
    public var openingBalanceMinor: Int64
    public var isArchived: Bool
    /// Counted in the total balance, net worth and forecast. Off for e.g. a shared or business account.
    public var includeInTotal: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "account"

    enum CodingKeys: String, CodingKey {
        case id, name, kind, currencyCode, iban, bankName, bankIdentificationHash, openingBalanceMinor
        case isArchived, includeInTotal, createdAt, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(Kind.self, forKey: .kind)
        currencyCode = try c.decode(String.self, forKey: .currencyCode)
        iban = try c.decodeIfPresent(String.self, forKey: .iban)
        bankName = try c.decodeIfPresent(String.self, forKey: .bankName)
        bankIdentificationHash = try c.decodeIfPresent(String.self, forKey: .bankIdentificationHash)
        openingBalanceMinor = try c.decode(Int64.self, forKey: .openingBalanceMinor)
        isArchived = try c.decode(Bool.self, forKey: .isArchived)
        includeInTotal = try c.decodeIfPresent(Bool.self, forKey: .includeInTotal) ?? true
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public init(id: UUID = UUID(), name: String, kind: Kind = .checking, currency: Currency = .eur, iban: String? = nil, bankName: String? = nil, openingBalance: Int64 = 0, now: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.currencyCode = currency.code
        self.iban = iban.map(IBAN.normalize)
        self.bankName = bankName
        self.bankIdentificationHash = nil
        self.openingBalanceMinor = openingBalance
        self.isArchived = false
        self.includeInTotal = true
        self.createdAt = now
        self.updatedAt = now
    }

    public var currency: Currency { Currency(code: currencyCode) ?? .eur }
}

/// Spending/income category. System categories carry a `systemKey` for localisation and rules.
public struct TransactionCategory: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public enum Kind: String, Codable, Sendable {
        case expense, income, transfer
    }

    public var id: UUID
    public var name: String
    public var systemKey: String?
    public var kind: Kind
    /// SF Symbol name.
    public var symbol: String
    public var parentID: UUID?
    public var sortOrder: Int

    public static let databaseTableName = "category"

    public init(id: UUID = UUID(), name: String, systemKey: String? = nil, kind: Kind = .expense, symbol: String = "tag", parentID: UUID? = nil, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.systemKey = systemKey
        self.kind = kind
        self.symbol = symbol
        self.parentID = parentID
        self.sortOrder = sortOrder
    }
}

/// A booking on an account.
public struct TransactionRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public enum Source: String, Codable, Sendable {
        case manual, csv, camt, enableBanking
    }

    public var id: UUID
    public var accountID: UUID
    /// ISO date `yyyy-MM-dd` – sortable as text, no time zone surprises.
    public var bookingDate: String
    public var valueDate: String?
    public var amountMinor: Int64
    public var currencyCode: String
    public var counterpartyName: String?
    public var counterpartyIBAN: String?
    public var purpose: String?
    public var bookingText: String?
    public var bankReference: String?
    public var isPending: Bool
    public var categoryID: UUID?
    public var note: String?
    /// Import identity (see `ImportedTransaction.fingerprint`); `nil` for manual entries.
    public var fingerprint: String?
    public var source: Source
    /// Optional tax relevance marker (see `TaxTag`).
    public var taxTag: String?
    public var createdAt: Date
    public var updatedAt: Date

    public static let databaseTableName = "transaction"

    public var amount: Money {
        Money(minorUnits: amountMinor, currency: Currency(code: currencyCode) ?? .eur)
    }

    public init(id: UUID = UUID(), accountID: UUID, bookingDate: BankDate, amount: Money, counterpartyName: String? = nil, purpose: String? = nil, categoryID: UUID? = nil, note: String? = nil, now: Date = Date()) {
        self.id = id
        self.accountID = accountID
        self.bookingDate = bookingDate.description
        self.valueDate = nil
        self.amountMinor = amount.minorUnits
        self.currencyCode = amount.currency.code
        self.counterpartyName = counterpartyName
        self.counterpartyIBAN = nil
        self.purpose = purpose
        self.bookingText = nil
        self.bankReference = nil
        self.isPending = false
        self.categoryID = categoryID
        self.note = note
        self.fingerprint = nil
        self.source = .manual
        self.taxTag = nil
        self.createdAt = now
        self.updatedAt = now
    }

    init(imported: ImportedTransaction, accountID: UUID, source: Source, now: Date) {
        self.id = UUID()
        self.accountID = accountID
        self.bookingDate = imported.bookingDate.description
        self.valueDate = imported.valueDate?.description
        self.amountMinor = imported.amount.minorUnits
        self.currencyCode = imported.amount.currency.code
        self.counterpartyName = imported.counterpartyName
        self.counterpartyIBAN = imported.counterpartyIBAN
        self.purpose = imported.purpose
        self.bookingText = imported.bookingText
        self.bankReference = imported.bankReference
        self.isPending = imported.isPending
        self.categoryID = nil
        self.note = nil
        self.fingerprint = imported.fingerprint
        self.source = source
        self.taxTag = nil
        self.createdAt = now
        self.updatedAt = now
    }
}
