// SPDX-License-Identifier: MPL-2.0

#if os(iOS)
import ActivityKit
import Foundation

/// Live Activity during a trip: today's spending and the own balance on the Lock Screen and in the
/// Dynamic Island. Amounts arrive as finished text (formatted, or hidden in discreet mode).
struct TripActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var todayText: String
        var balanceText: String
        /// "Du bekommst" / "Du schuldest" / "Quitt" – the meaning never depends on colour alone.
        var balanceLabel: String
        var isOwed: Bool
    }

    var groupID: UUID
    var name: String
    var symbol: String
}
#endif
