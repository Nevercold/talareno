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

/// Inline, auto-dismissing feedback (instead of alerts for routine results, HIG feedback.md).
struct BannerView: View {
    let banner: AppModel.Banner
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? .orange : .green)
                .accessibilityHidden(true)
            Text(banner.text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Schließen", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .task(id: banner.id) {
            try? await Task.sleep(for: .seconds(banner.isError ? 8 : 4))
            dismiss()
        }
    }
}

extension View {
    /// Attaches the model's banner to the bottom of a screen.
    func banner(_ model: AppModel) -> some View {
        safeAreaInset(edge: .bottom) {
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: model.banner)
    }
}
