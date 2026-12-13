// SPDX-License-Identifier: MPL-2.0

import LocalAuthentication
import SwiftUI

/// Optional app lock with Face ID / Touch ID / device passcode.
/// Note: this is a UI lock. The data itself is protected by Data Protection and our encryption (docs/architecture.md).
@MainActor
@Observable
final class AppLock {
    var isLocked = false
    var lastError: String?

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "appLockEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "appLockEnabled") }
    }

    func lockIfEnabled() {
        if isEnabled { isLocked = true }
    }

    func unlock() async {
        let context = LAContext()
        context.localizedCancelTitle = "Abbrechen"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set on the device – nothing to unlock with; do not lock people out.
            isLocked = false
            return
        }
        do {
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Talareno entsperren") {
                isLocked = false
                lastError = nil
            }
        } catch {
            lastError = "Entsperren fehlgeschlagen. Versuche es erneut."
        }
    }
}

/// Covers the content while locked or while the app is in the app switcher.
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
                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}
