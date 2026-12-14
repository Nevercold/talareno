// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the iPhone sends to the Apple Watch (WatchConnectivity application context): finished,
/// formatted text only – the watch stores no database and no keys.
struct WatchPayload: Codable, Equatable {
    struct Payment: Codable, Equatable, Hashable {
        let name: String
        let dateText: String
        let amountText: String
    }

    struct GroupBalance: Codable, Equatable, Hashable {
        let name: String
        let symbol: String
        /// "Du bekommst" / "Du schuldest" / "Quitt" – meaning never by colour alone.
        let label: String
        let amountText: String
    }

    var updatedAt: Date
    var balanceText: String?
    var projectedText: String?
    var upcoming: [Payment]
    var groups: [GroupBalance]
    var discreet: Bool

    static let contextKey = "payload"
}

/// A quick expense entered on the watch; the iPhone books it.
struct WatchExpense: Codable, Equatable {
    var amountText: String
    var note: String

    static let messageKey = "expense"
}
