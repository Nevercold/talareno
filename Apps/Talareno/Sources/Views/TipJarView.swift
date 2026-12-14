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

    @State private var products: [Product] = []
    @State private var loading = true
    @State private var purchasing: String?
    @State private var thanked = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                Text("Talareno ist kostenlos, ohne Werbung und ohne Abo. Wenn dir die App hilft, kannst du die Entwicklung mit einem Trinkgeld unterstützen. Es schaltet nichts frei – alles bleibt für alle gleich.")
                    .font(.callout)
            }
            Section {
                if loading {
                    HStack { ProgressView(); Text("Lädt …").foregroundStyle(.secondary) }
                } else if products.isEmpty {
                    Label("Trinkgeld ist gerade nicht verfügbar. Versuch es später noch einmal.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(products, id: \.id) { product in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(product.displayName)
                                if !product.description.isEmpty {
                                    Text(product.description).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button(product.displayPrice) { buy(product) }
                                .buttonStyle(.bordered)
                                .disabled(purchasing != nil)
                                .overlay { if purchasing == product.id { ProgressView() } }
                        }
                    }
                }
                if let failure {
                    Text(verbatim: failure).font(.footnote).foregroundStyle(.secondary)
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
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        let loaded = (try? await Product.products(for: Self.productIDs)) ?? []
        products = loaded.sorted { $0.price < $1.price }
    }

    private func buy(_ product: Product) {
        purchasing = product.id
        failure = nil
        Task {
            defer { purchasing = nil }
            do {
                if case let .success(.verified(transaction)) = try await product.purchase() {
                    await transaction.finish()
                    thanked = true
                }
            } catch {
                failure = error.localizedDescription
            }
        }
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
