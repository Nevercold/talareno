// SPDX-License-Identifier: MPL-2.0

import Foundation
import Observation
import WatchConnectivity

/// Watch side of WatchConnectivity: keeps the last overview from the iPhone and sends quick expenses.
@MainActor
@Observable
final class WatchStore: NSObject {
    private(set) var payload: WatchPayload?
    private(set) var status: String?
    private(set) var isSending = false

    override init() {
        super.init()
        payload = UserDefaults.standard.data(forKey: "payload").flatMap { try? JSONDecoder().decode(WatchPayload.self, from: $0) }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func receive(_ data: Data) {
        guard let decoded = try? JSONDecoder().decode(WatchPayload.self, from: data) else { return }
        payload = decoded
        UserDefaults.standard.set(data, forKey: "payload")
    }

    func send(_ expense: WatchExpense) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable, let data = try? JSONEncoder().encode(expense) else {
            status = "Dein iPhone ist gerade nicht erreichbar."
            return
        }
        isSending = true
        status = nil
        session.sendMessage([WatchExpense.messageKey: data]) { reply in
            let ok = reply["ok"] as? Bool == true
            Task { @MainActor in
                self.isSending = false
                self.status = ok ? "Gebucht." : "Der Betrag konnte nicht gebucht werden."
            }
        } errorHandler: { _ in
            Task { @MainActor in
                self.isSending = false
                self.status = "Senden fehlgeschlagen."
            }
        }
    }
}

extension WatchStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard let data = session.receivedApplicationContext[WatchPayload.contextKey] as? Data else { return }
        Task { @MainActor in self.receive(data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchPayload.contextKey] as? Data else { return }
        Task { @MainActor in self.receive(data) }
    }
}
