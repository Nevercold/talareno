// SPDX-License-Identifier: MPL-2.0

#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: context.attributes.symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.name).font(.headline).lineLimit(1)
                    Text("Heute \(context.state.todayText)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(context.state.balanceLabel).font(.caption).foregroundStyle(.secondary)
                    Text(context.state.balanceText).font(.title3.weight(.semibold)).monospacedDigit()
                }
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.name, systemImage: context.attributes.symbol).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.balanceText).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("Heute \(context.state.todayText)")
                        Spacer()
                        Text(context.state.balanceLabel)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: context.attributes.symbol).accessibilityLabel(context.attributes.name)
            } compactTrailing: {
                Text(context.state.todayText).monospacedDigit()
            } minimal: {
                Image(systemName: context.attributes.symbol).accessibilityLabel(context.attributes.name)
            }
        }
    }
}
#endif
