// SPDX-License-Identifier: MPL-2.0

import SwiftUI

@main
struct TalarenoApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var model = AppDependencies.model
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tipObserver = TipTransactionObserver.start()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(lock)
                .overlay {
                    // With the lock on, the app switcher snapshot shows the cover too.
                    if lock.isLocked || (lock.isEnabled && scenePhase != .active) {
                        PrivacyCover(showsUnlock: lock.isLocked && scenePhase == .active && !lock.isAuthenticating,
                                     unlock: { Task { await lock.unlock() } }, errorText: lock.lastError)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background: lock.enteredBackground()
                    #if os(macOS)
                    case .inactive: lock.enteredBackground()
                    #endif
                    case .active:
                        Task { await lock.becameActive() }
                        model.refresh()
                        model.consumePendingQuickEntry()
                        Task { await model.cloud.syncNow(); await model.bank.refreshAll(userInitiated: false) }
                        if UserDefaults.standard.bool(forKey: "usesForeignCurrency") {
                            Task { await model.exchangeRates.refreshIfNeeded() }
                        }
                    default: break
                    }
                }
                .task {
                    #if os(iOS)
                    WatchBridge.shared.activate()
                    ToastWindows.install(model: model, lock: lock)
                    #endif
                    model.cloud.startIfEnabled()
                    await lock.unlock()
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Neuer Umsatz") { model.isPresentingAddTransaction = true }
                    .keyboardShortcut("n")
                Button("Kontoauszug importieren …") { model.isPresentingImport = true }
                    .keyboardShortcut("i")
            }
            CommandGroup(after: .sidebar) {
                DiscreetModeCommand()
            }
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(model)
                .environment(lock)
        }
        #endif
    }
}

/// View menu entry for discreet mode – every toolbar command is also in the menu bar on the Mac
/// (HIG the-menu-bar.md).
struct DiscreetModeCommand: View {
    @AppStorage("discreetMode") private var discreet = false

    var body: some View {
        Toggle("Beträge verbergen", isOn: $discreet)
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .onChange(of: discreet) { AppDependencies.model.writeWidgetSnapshot() }
    }
}
