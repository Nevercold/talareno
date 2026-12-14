// SPDX-License-Identifier: MPL-2.0

import AppIntents
import SwiftUI
import WidgetKit

@main
struct TalarenoWidgets: WidgetBundle {
    var body: some Widget {
        ForecastWidget()
        #if os(iOS)
        QuickEntryControl()
        TripLiveActivity()
        #endif
    }
}

// MARK: Forecast widget

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: Date(), snapshot: context.isPreview ? .placeholder : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        // The app reloads timelines after each change; this is only a fallback.
        let entry = SnapshotEntry(date: Date(), snapshot: WidgetSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600))))
    }
}

/// Glanceable answer to "Wie viel bleibt bis Monatsende?" – not just a launcher (HIG widgets.md).
struct ForecastWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "digital.wltr.talareno.forecast", provider: SnapshotProvider()) { entry in
            ForecastWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Monatsende")
        .description("Kontostand jetzt und voraussichtlich am Monatsende.")
        .supportedFamilies(Self.families)
    }

    static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium]
        #endif
    }
}

struct ForecastWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private func amount(_ text: String?) -> String {
        guard let snapshot = entry.snapshot, !snapshot.discreet else { return "•••" }
        return text ?? "–"
    }

    var body: some View {
        if let snapshot = entry.snapshot {
            switch family {
            #if os(iOS)
            case .accessoryInline:
                Text("Monatsende: \(amount(snapshot.projectedText))")
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Text("Monatsende").font(.caption2).widgetAccentable()
                    Text(amount(snapshot.projectedText)).font(.headline).monospacedDigit()
                    Text("Jetzt \(amount(snapshot.balanceText))").font(.caption2).monospacedDigit()
                }
            #endif
            case .systemMedium:
                HStack(alignment: .top, spacing: 16) {
                    summary(snapshot)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Noch fällig").font(.caption).foregroundStyle(.secondary)
                        ForEach(snapshot.upcoming.prefix(3), id: \.self) { payment in
                            HStack {
                                Text(payment.name).lineLimit(1)
                                Spacer()
                                Text(amount(payment.amountText)).monospacedDigit()
                            }
                            .font(.caption)
                        }
                        if snapshot.upcoming.isEmpty {
                            Text("Keine festen Zahlungen mehr").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            default:
                summary(snapshot)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "chart.line.downtrend.xyaxis").foregroundStyle(.tint)
                Text("Öffne Talareno, um die Übersicht zu laden.").font(.caption)
            }
        }
    }

    private func summary(_ snapshot: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Am Monatsende").font(.caption).foregroundStyle(.secondary)
            Text(amount(snapshot.projectedText))
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text("Jetzt").font(.caption2).foregroundStyle(.secondary)
            Text(amount(snapshot.balanceText)).font(.subheadline).monospacedDigit().lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Control Center / Lock Screen / Action button

#if os(iOS)
struct QuickEntryControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "digital.wltr.talareno.quick-entry") {
            ControlWidgetButton(action: OpenQuickEntryIntent()) {
                Label("Ausgabe erfassen", systemImage: "eurosign.circle")
            }
        }
        .displayName("Ausgabe erfassen")
        .description("Öffnet die Schnellerfassung in Talareno.")
    }
}
#endif
