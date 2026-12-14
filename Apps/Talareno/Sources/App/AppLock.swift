// SPDX-License-Identifier: MPL-2.0

import LocalAuthentication
import SwiftUI

/// Optional app lock with Face ID / Touch ID / device passcode. Locks at launch and when the app comes back
/// after `timeout` in the background, so a quick switch to another app does not ask again.
/// Note: this is a UI lock. The data itself is protected by Data Protection and our encryption (docs/architecture.md).
@MainActor
@Observable
final class AppLock {
    enum Timeout: Int, CaseIterable, Identifiable {
        case immediately = 0
        case oneMinute = 60
        case fiveMinutes = 300
        case fifteenMinutes = 900
        case oneHour = 3600

        var id: Int { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .immediately: "Sofort"
            case .oneMinute: "Nach 1 Minute"
            case .fiveMinutes: "Nach 5 Minuten"
            case .fifteenMinutes: "Nach 15 Minuten"
            case .oneHour: "Nach 1 Stunde"
            }
        }
    }

    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    var lastError: String?
    /// When the app left the foreground while unlocked.
    @ObservationIgnored private var backgroundedAt: Date?

    private static let enabledKey = "appLockEnabled"
    private static let timeoutKey = "appLockTimeout"

    init() {
        isLocked = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    var isEnabled: Bool {
        get { access(keyPath: \.isEnabled); return UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            withMutation(keyPath: \.isEnabled) { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
            if !newValue { isLocked = false; backgroundedAt = nil }
        }
    }

    var timeout: Timeout {
        get {
            access(keyPath: \.timeout)
            return (UserDefaults.standard.object(forKey: Self.timeoutKey) as? Int).flatMap(Timeout.init(rawValue:)) ?? .fiveMinutes
        }
        set { withMutation(keyPath: \.timeout) { UserDefaults.standard.set(newValue.rawValue, forKey: Self.timeoutKey) } }
    }

    /// Hide the content (also in the app switcher snapshot) while locked or away with the lock on.
    var obscuresContent: Bool { isLocked }

    func enteredBackground(at now: Date = Date()) {
        // The Face ID prompt itself makes the app inactive; ignore that.
        guard isEnabled, !isLocked, !isAuthenticating, backgroundedAt == nil else { return }
        backgroundedAt = now
        if timeout == .immediately { isLocked = true }
    }

    /// Back in front: locks when the app was away for `timeout` or longer (or the clock went backwards),
    /// then asks right away.
    func becameActive(at now: Date = Date()) async {
        if let since = backgroundedAt {
            backgroundedAt = nil
            let away = now.timeIntervalSince(since)
            if isEnabled, away >= Double(timeout.rawValue) || away < 0 { isLocked = true }
        }
        if isLocked { await unlock() }
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Abbrechen")
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set on the device – nothing to unlock with; do not lock people out.
            isLocked = false
            return
        }
        do {
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Talareno entsperren")) {
                isLocked = false
                lastError = nil
            }
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            lastError = nil
        } catch {
            lastError = String(localized: "Entsperren fehlgeschlagen. Versuche es erneut.")
        }
    }

    /// Turning the lock on or off asks for the device owner first.
    func setEnabled(_ enabled: Bool) async {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            lastError = String(localized: "Richte auf diesem Gerät einen Code ein, um die App-Sperre zu nutzen.")
            return
        }
        let reason = enabled ? String(localized: "App-Sperre einschalten") : String(localized: "App-Sperre ausschalten")
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true else { return }
        lastError = nil
        isEnabled = enabled
    }
}

/// Covers the content while locked.
struct PrivacyCover: View {
    let showsUnlock: Bool
    let unlock: () -> Void
    var errorText: String?

    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Talareno ist gesperrt")
                    .font(.headline)
                if showsUnlock {
                    Button("Entsperren", action: unlock)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}
