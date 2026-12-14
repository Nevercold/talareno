// SPDX-License-Identifier: MPL-2.0
//
// Enable Banking API (https://enablebanking.com/docs/api/reference/) – only the fields the app
// uses. All non-essential fields are optional so additions on their side never break decoding.

import Foundation

public struct ASPSP: Codable, Hashable, Sendable {
    public let name: String
    public let country: String
    public let logo: String?
    public let psuTypes: [String]?
    /// Maximum consent duration in seconds (most banks: 180 days).
    public let maximumConsentValidity: Int?

    enum CodingKeys: String, CodingKey {
        case name, country, logo
        case psuTypes = "psu_types"
        case maximumConsentValidity = "maximum_consent_validity"
    }
}

struct ASPSPList: Decodable {
    let aspsps: [ASPSP]
}

struct AuthRequest: Encodable {
    struct Access: Encodable {
        let validUntil: String
        enum CodingKeys: String, CodingKey { case validUntil = "valid_until" }
    }
    struct Bank: Encodable {
        let name: String
        let country: String
    }
    let access: Access
    let aspsp: Bank
    let state: String
    let redirectURL: String
    let psuType: String

    enum CodingKeys: String, CodingKey {
        case access, aspsp, state
        case redirectURL = "redirect_url"
        case psuType = "psu_type"
    }
}

public struct AuthResponse: Decodable, Sendable {
    public let url: URL
    public let authorizationID: String?

    enum CodingKeys: String, CodingKey {
        case url
        case authorizationID = "authorization_id"
    }
}

struct SessionRequest: Encodable {
    let code: String
}

public struct AccountReference: Codable, Hashable, Sendable {
    public let iban: String?
    public let other: OtherIdentification?

    public struct OtherIdentification: Codable, Hashable, Sendable {
        public let identification: String?
    }
}

public struct SessionAccount: Codable, Hashable, Sendable {
    /// Session-scoped id used in `/accounts/{uid}/…` – changes with every new session.
    public let uid: String
    public let accountID: AccountReference?
    public let name: String?
    public let currency: String?
    public let product: String?
    public let details: String?
    /// ISO 20022 type: CACC current, SVGS savings, CARD card, LOAN, …
    public let cashAccountType: String?
    /// Stable across sessions (and across users of a joint account) – use to re-link accounts.
    public let identificationHash: String?

    enum CodingKeys: String, CodingKey {
        case uid, name, currency, product, details
        case accountID = "account_id"
        case cashAccountType = "cash_account_type"
        case identificationHash = "identification_hash"
    }

    public init(uid: String, accountID: AccountReference? = nil, name: String? = nil, currency: String? = nil, product: String? = nil,
                details: String? = nil, cashAccountType: String? = nil, identificationHash: String? = nil) {
        self.uid = uid
        self.accountID = accountID
        self.name = name
        self.currency = currency
        self.product = product
        self.details = details
        self.cashAccountType = cashAccountType
        self.identificationHash = identificationHash
    }

    /// A readable account name: product or description from the bank, else the IBAN's last digits.
    public var displayName: String? {
        for candidate in [product, details] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return nil
    }

    public var ibanSuffix: String? {
        guard let iban = accountID?.iban?.replacingOccurrences(of: " ", with: ""), iban.count >= 4 else { return nil }
        return String(iban.suffix(4))
    }
}

/// `GET /accounts/{uid}/details` – the same fields as a session account, without the uid.
struct AccountDetailsResponse: Decodable {
    let accountID: AccountReference?
    let name: String?
    let currency: String?
    let product: String?
    let details: String?
    let cashAccountType: String?
    let identificationHash: String?

    enum CodingKeys: String, CodingKey {
        case name, currency, product, details
        case accountID = "account_id"
        case cashAccountType = "cash_account_type"
        case identificationHash = "identification_hash"
    }
}

public struct SessionResponse: Decodable, Sendable {
    public struct Access: Decodable, Sendable {
        public let validUntil: String?
        enum CodingKeys: String, CodingKey { case validUntil = "valid_until" }
    }
    public let sessionID: String
    public let accounts: [SessionAccount]
    public let access: Access?

    enum CodingKeys: String, CodingKey {
        case accounts, access
        case sessionID = "session_id"
    }
}

public struct AmountType: Codable, Hashable, Sendable {
    public let currency: String
    public let amount: String
}

public struct Balance: Codable, Hashable, Sendable {
    public let name: String?
    public let balanceAmount: AmountType
    public let balanceType: String?
    public let referenceDate: String?

    enum CodingKeys: String, CodingKey {
        case name
        case balanceAmount = "balance_amount"
        case balanceType = "balance_type"
        case referenceDate = "reference_date"
    }
}

struct BalanceList: Decodable {
    let balances: [Balance]
}

public struct PartyIdentification: Codable, Hashable, Sendable {
    public let name: String?
}

public struct BankTransaction: Codable, Hashable, Sendable {
    public let entryReference: String?
    public let transactionID: String?
    public let transactionAmount: AmountType
    /// `CRDT` or `DBIT`.
    public let creditDebitIndicator: String
    /// `BOOK`, `PDNG`, …
    public let status: String?
    public let bookingDate: String?
    public let valueDate: String?
    public let transactionDate: String?
    public let creditor: PartyIdentification?
    public let creditorAccount: AccountReference?
    public let debtor: PartyIdentification?
    public let debtorAccount: AccountReference?
    public let remittanceInformation: [String]?
    public let note: String?

    enum CodingKeys: String, CodingKey {
        case status, creditor, debtor, note
        case entryReference = "entry_reference"
        case transactionID = "transaction_id"
        case transactionAmount = "transaction_amount"
        case creditDebitIndicator = "credit_debit_indicator"
        case bookingDate = "booking_date"
        case valueDate = "value_date"
        case transactionDate = "transaction_date"
        case creditorAccount = "creditor_account"
        case debtorAccount = "debtor_account"
        case remittanceInformation = "remittance_information"
    }
}

struct TransactionPage: Decodable {
    let transactions: [BankTransaction]
    let continuationKey: String?

    enum CodingKeys: String, CodingKey {
        case transactions
        case continuationKey = "continuation_key"
    }
}

struct APIErrorBody: Decodable {
    let code: Int?
    let error: String?
    let message: String?
    let detail: String?
}
