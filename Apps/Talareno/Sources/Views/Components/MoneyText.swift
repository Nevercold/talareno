// SPDX-License-Identifier: MPL-2.0

import Money
import SwiftUI

/// Shows an amount with tabular digits. In discreet mode the amount is hidden.
///
/// Direction is never shown by colour alone (HIG accessibility.md / color.md): the sign is part
/// of the text, and the accessibility label says "Einnahme"/"Ausgabe".
struct MoneyText: View {
    let money: Money
    var showsSign = true
    var colorsIncome = true
    @AppStorage("discreetMode") private var discreet = false

    var body: some View {
        Text(discreet ? "•••" : text)
            .monospacedDigit()
            .foregroundStyle(colorsIncome && money.isPositive && !discreet ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
            .contentTransition(.numericText())
            .accessibilityLabel(discreet ? "Betrag verborgen" : accessibilityText)
    }

    private var text: String {
        let formatted = money.formatted()
        guard showsSign, money.isPositive else { return formatted }
        return "+" + formatted
    }

    private var accessibilityText: String {
        guard showsSign else { return money.formatted() }
        let absolute = (try? money.isNegative ? money.negated() : money) ?? money
        return money.isNegative ? "Ausgabe \(absolute.formatted())" : "Einnahme \(absolute.formatted())"
    }
}

/// Short feedback as a floating capsule at the bottom (same style as Porthole): material background,
/// hairline border, soft shadow. Confirmations disappear after a moment; errors stay longer and can be
/// tapped away. Announced to VoiceOver instead of being focusable (HIG feedback.md: no alerts for
/// routine results).
struct ToastView: View {
    let banner: AppModel.Banner
    let dismiss: () -> Void

    var body: some View {
        Label {
            Text(banner.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .contentShape(Capsule())
        .onTapGesture(perform: dismiss)
        .accessibilityHidden(true) // announced instead
        .task(id: banner.id) {
            AccessibilityNotification.Announcement(banner.text).post()
            // Long enough to read: 1.6 s like Porthole, plus time for longer texts; errors stay longer.
            let seconds = min(8, max(1.6, Double(banner.text.count) / 18)) + (banner.isError ? 3 : 0)
            try? await Task.sleep(for: .seconds(seconds))
            dismiss()
        }
    }
}

extension View {
    /// Shows the model's toast at the bottom of a screen (macOS). On iOS the toast lives in its own window
    /// above everything (`ToastWindows`), so sheets never hide it.
    @ViewBuilder
    func banner(_ model: AppModel) -> some View {
        #if os(iOS)
        self
        #else
        overlay(alignment: .bottom) { ToastHost(model: model) }
        #endif
    }
}

/// The toast with its animation and haptics, for whichever container shows it.
struct ToastHost: View {
    let model: AppModel
    var lock: AppLock?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let banner = model.banner, lock?.isLocked != true {
                ToastView(banner: banner) { if model.banner == banner { model.banner = nil } }
                    .id(banner.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.banner)
        #if os(iOS)
        .sensoryFeedback(trigger: model.banner) { _, new in
            guard let new else { return nil }
            return new.isError ? .warning : .success
        }
        #endif
    }
}

#if os(iOS)
import UIKit

/// One transparent window per scene above sheets and alerts that shows the toast. It takes no touches at all
/// (the toast dismisses itself), so it can never block the app underneath.
@MainActor
enum ToastWindows {
    private static var windows: [ObjectIdentifier: UIWindow] = [:]
    private static var observer: NSObjectProtocol?

    static func install(model: AppModel, lock: AppLock) {
        attach(model: model, lock: lock)
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { attach(model: model, lock: lock) }
        }
    }

    private static func attach(model: AppModel, lock: AppLock) {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) where windows[ObjectIdentifier(scene)] == nil {
            let window = UIWindow(windowScene: scene)
            window.isUserInteractionEnabled = false
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: ToastHost(model: model, lock: lock))
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.isHidden = false
            windows[ObjectIdentifier(scene)] = window
        }
    }
}
#endif
