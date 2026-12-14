// SPDX-License-Identifier: MPL-2.0

import SwiftUI

/// Where the exchange rate comes from: the ECB reference rate of a day, or the user's own rate.
struct RateSourceNote: View {
    let isAutomatic: Bool
    let day: String?
    let useAutomatic: () -> Void

    var body: some View {
        if isAutomatic {
            if let day {
                Text("EZB-Referenzkurs vom \(ExchangeRates.dayText(day)). Zahlst du mit Karte, rechnet deine Bank eventuell leicht anders.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("Für diese Währung oder dieses Datum gibt es noch keinen EZB-Kurs. Trag den Kurs selbst ein.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            Button("EZB-Kurs verwenden", systemImage: "arrow.triangle.2.circlepath", action: useAutomatic)
                .font(.footnote)
        }
    }
}
