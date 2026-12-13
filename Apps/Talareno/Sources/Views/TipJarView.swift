// SPDX-License-Identifier: MPL-2.0

import StoreKit
import SwiftUI

/// Optional tip via In-App Purchase (App Review Guideline 3.1.1: tips to the developer must use IAP).
/// No feature depends on it, and the app never asks unprompted (docs/architecture.md).
struct TipJarView: View {
    static let productIDs = [
        "digital.wltr.talareno.tip.coffee",
        "digital.wltr.talareno.tip.lunch",
        "digital.wltr.talareno.tip.generous",
    ]

    @State private var thanked = false

    var body: some View {
        Form {
            Section {
                Text("Talareno ist kostenlos, ohne Werbung und ohne Abo. Wenn dir die App hilft, kannst du die Entwicklung mit einem Trinkgeld unterstützen. Es schaltet nichts frei – alles bleibt für alle gleich.")
                    .font(.callout)
            }
            Section {
                StoreView(ids: Self.productIDs)
                    .productViewStyle(.compact)
                    .storeButton(.hidden, for: .cancellation)
                    .onInAppPurchaseCompletion { _, result in
                        if case let .success(.success(verification)) = result, case let .verified(transaction) = verification {
                            await transaction.finish()
                            thanked = true
                        }
                    }
            }
            if thanked {
                Section {
                    Label("Danke! Das hilft wirklich.", systemImage: "heart.fill")
                        .foregroundStyle(.pink)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Talareno unterstützen")
    }
}

/// Finishes tip transactions that complete outside the view (e.g. Ask to Buy, interrupted purchases).
enum TipTransactionObserver {
    static func start() -> Task<Void, Never> {
        Task.detached(priority: .background) {
            for await update in Transaction.updates {
                if case let .verified(transaction) = update {
                    await transaction.finish()
                }
            }
        }
    }
}
