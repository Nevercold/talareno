// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Money
import Storage
#if os(iOS)
import WatchConnectivity
#endif

extension AppModel {
    /// Sends the current overview to the Apple Watch (if one is paired and the app installed).
    func writeWatchPayload() {
        #if os(iOS)
        let discreet = UserDefaults.standard.bool(forKey: "discreetMode")
        let groups = groupStore.groups.compactMap { group -> WatchPayload.GroupBalance? in
            guard let detail = groupStore.detail(group.id), let me = detail.me else { return nil }
            let balance = detail.balances[me.id] ?? .zero(group.currency)
            let absolute = (try? balance.isNegative ? balance.negated() : balance) ?? balance
            return WatchPayload.GroupBalance(
                name: group.name, symbol: group.symbol,
                label: balance.isZero ? String(localized: "Quitt") : (balance.isPositive ? String(localized: "Du bekommst") : String(localized: "Du schuldest")),
                amountText: balance.isZero ? "" : absolute.formatted()
            )
        }
        let payload = WatchPayload(
            updatedAt: Date(),
            balanceText: totalBalance?.formatted(),
            projectedText: forecast?.projectedBalance.formatted(),
            upcoming: (forecast?.upcoming ?? []).prefix(5).map {
                .init(name: $0.name, dateText: $0.date.date.formatted(.dateTime.day().month()), amountText: $0.amount.formatted())
            },
            groups: groups,
            discreet: discreet
        )
        WatchBridge.shared.send(payload)
        #endif
    }

    /// Books an expense entered on the watch into the first own account.
    func addFromWatch(_ expense: WatchExpense) -> Bool {
        guard let value = AmountInput.parse(expense.amountText), value > 0,
              let account = accounts.first(where: { !$0.name.hasSuffix(" (Demo)") }) ?? accounts.first,
              let money = try? Money(value, currency: account.currency),
              let negative = try? money.negated()
        else { return false }
        let note = expense.note.trimmingCharacters(in: .whitespacesAndNewlines)
        addTransaction(TransactionRecord(accountID: account.id, bookingDate: .today, amount: negative,
                                         counterpartyName: note.isEmpty ? nil : String(note.prefix(80)), note: "Apple Watch"))
        return true
    }
}

#if os(iOS)
/// WatchConnectivity on the iPhone side.
@MainActor
final class WatchBridge: NSObject {
    static let shared = WatchBridge()
    private var lastSent: WatchPayload?

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ payload: WatchPayload) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        var comparable = payload
        comparable.updatedAt = .distantPast
        guard comparable != lastSent, let data = try? JSONEncoder().encode(payload) else { return }
        lastSent = comparable
        try? session.updateApplicationContext([WatchPayload.contextKey: data])
    }
}

/// Lets a non-Sendable reply handler cross into the main actor (it is called exactly once).
private struct ReplyBox: @unchecked Sendable {
    let reply: ([String: Any]) -> Void
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in AppDependencies.model.writeWatchPayload() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let box = ReplyBox(reply: replyHandler)
        guard let data = message[WatchExpense.messageKey] as? Data,
              let expense = try? JSONDecoder().decode(WatchExpense.self, from: data)
        else {
            box.reply(["ok": false])
            return
        }
        Task { @MainActor in
            box.reply(["ok": AppDependencies.model.addFromWatch(expense)])
        }
    }
}
#endif
