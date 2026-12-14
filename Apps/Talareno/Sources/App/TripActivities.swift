// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Storage
#if os(iOS)
import ActivityKit
#endif

/// Starts, updates and ends the trip Live Activity (iOS only).
@MainActor
enum TripActivities {
    static var isSupported: Bool {
        #if os(iOS)
        ActivityAuthorizationInfo().areActivitiesEnabled
        #else
        false
        #endif
    }

    static func isRunning(for groupID: UUID) -> Bool {
        #if os(iOS)
        Activity<TripActivityAttributes>.activities.contains { $0.attributes.groupID == groupID }
        #else
        false
        #endif
    }

    static func start(_ detail: GroupStore.Detail) {
        #if os(iOS)
        guard !isRunning(for: detail.group.id) else { return }
        let attributes = TripActivityAttributes(groupID: detail.group.id, name: detail.group.name, symbol: detail.group.symbol)
        _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state(detail), staleDate: nil))
        #endif
    }

    static func end(_ groupID: UUID) {
        #if os(iOS)
        Task {
            for activity in Activity<TripActivityAttributes>.activities where activity.attributes.groupID == groupID {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    /// Called after every refresh: keeps running activities current, ends those of removed groups.
    static func update(store: GroupStore) {
        #if os(iOS)
        // States are computed here (main actor); the activities are looked up again inside the task.
        var states: [UUID: TripActivityAttributes.ContentState] = [:]
        for activity in Activity<TripActivityAttributes>.activities {
            let groupID = activity.attributes.groupID
            if let detail = store.detail(groupID), !detail.group.isArchived { states[groupID] = state(detail) }
        }
        Task {
            for activity in Activity<TripActivityAttributes>.activities {
                if let state = states[activity.attributes.groupID] {
                    await activity.update(ActivityContent(state: state, staleDate: nil))
                } else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private static func state(_ detail: GroupStore.Detail) -> TripActivityAttributes.ContentState {
        let discreet = UserDefaults.standard.bool(forKey: "discreetMode")
        let currency = detail.group.currency
        let today = BankDate.today.description
        let todayTotal = (try? Money.sum(detail.expenses.filter { $0.date == today && $0.currencyCode == currency.code }.map(\.amount), currency: currency)) ?? .zero(currency)
        let balance = detail.me.flatMap { detail.balances[$0.id] } ?? .zero(currency)
        let absolute = (try? balance.isNegative ? balance.negated() : balance) ?? balance
        func text(_ money: Money) -> String { discreet ? "•••" : money.formatted() }
        return TripActivityAttributes.ContentState(
            todayText: text(todayTotal),
            balanceText: balance.isZero ? "–" : text(absolute),
            balanceLabel: balance.isZero ? String(localized: "Quitt") : (balance.isPositive ? String(localized: "Du bekommst") : String(localized: "Du schuldest")),
            isOwed: balance.isPositive
        )
    }
    #endif
}
