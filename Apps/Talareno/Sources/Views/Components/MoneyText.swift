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
    /// Shows the model's toast at the bottom of a screen.
    func banner(_ model: AppModel) -> some View {
        overlay(alignment: .bottom) {
            if let banner = model.banner {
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
