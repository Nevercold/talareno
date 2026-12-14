// SPDX-License-Identifier: MPL-2.0

import FoundationModels
import Insights
import SwiftUI

/// "Fragen an deine Finanzen" – on-device only, clearly labelled (HIG generative-ai.md).
struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var exchanges: [(question: String, answer: String)] = []
    @State private var session: LanguageModelSession?
    @State private var isThinking = false
    @FocusState private var focused: Bool

    private let examples = [
        "Wie viel habe ich diesen Monat für Lebensmittel ausgegeben?",
        "Was habe ich 2026 bei Restaurants ausgegeben?",
        "Welche Abos habe ich und was kosten sie?",
        "Wie viel ging im November an Netflix?",
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Läuft mit Apple Intelligence vollständig auf deinem Gerät. Beträge stammen direkt aus deinen Daten; Formulierungen können trotzdem ungenau sein.", systemImage: "apple.intelligence")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let reason = AIAssistant.unavailableReason {
                    ContentUnavailableView("Nicht verfügbar", systemImage: "apple.intelligence", description: Text(reason))
                } else {
                    if exchanges.isEmpty {
                        Section("Beispiele") {
                            ForEach(examples, id: \.self) { example in
                                Button(example) { ask(example) }
                            }
                        }
                    }
                    ForEach(Array(exchanges.enumerated()), id: \.offset) { _, exchange in
                        Section {
                            Text(exchange.question).font(.headline)
                            Text(exchange.answer).textSelection(.enabled)
                        }
                    }
                    if isThinking {
                        HStack { ProgressView(); Text("Rechne …").foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Fragen")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .safeAreaInset(edge: .bottom) {
                if AIAssistant.isAvailable {
                    HStack {
                        TextField("Frage zu deinen Finanzen", text: $question, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .focused($focused)
                            .onSubmit { ask(question) }
                        Button("Senden", systemImage: "arrow.up.circle.fill") { ask(question) }
                            .labelStyle(.iconOnly)
                            .font(.title2)
                            .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || isThinking)
                    }
                    .padding()
                    .background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                if !exchanges.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Neu beginnen") { exchanges = []; session = nil }
                    }
                }
            }
        }
        #if os(macOS)
        // A List has no intrinsic height; without a frame the macOS sheet collapses to the toolbar.
        .frame(minWidth: 520, idealWidth: 600, minHeight: 560, idealHeight: 680)
        #endif
    }

    private func ask(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        question = ""
        isThinking = true
        Task {
            defer { isThinking = false }
            let session = session ?? makeSession()
            self.session = session
            do {
                let response = try await session.respond(to: trimmed)
                exchanges.append((trimmed, response.content))
            } catch {
                exchanges.append((trimmed, "Das konnte ich gerade nicht beantworten. Versuche es etwas anders formuliert."))
            }
        }
    }

    private func makeSession() -> LanguageModelSession {
        let rows = model.transactions.map { transaction in
            AIAssistant.Row(
                date: transaction.bookingDate, amountMinor: transaction.amountMinor, currency: transaction.currencyCode,
                payee: transaction.counterpartyName ?? "", purpose: transaction.purpose ?? "",
                category: model.category(transaction.categoryID)?.name ?? "Ohne Kategorie"
            )
        }
        let contracts = model.recurring.map { payment in
            "\(payment.displayName): \(payment.lastAmount.formatted()), \(payment.cadence.title), nächste \(payment.nextExpectedDate.description)"
        }
        return AIAssistant.makeSession(rows: rows, contracts: contracts, today: model.today)
    }
}
