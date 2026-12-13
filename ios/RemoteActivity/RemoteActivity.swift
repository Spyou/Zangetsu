import ActivityKit
import WidgetKit
import SwiftUI
/// Quick access only. No silent audio or invented background playback is used
/// to keep the process running. Stale snapshots are labelled explicitly.
/// Widget-extension entry point rendering the TV remote Live Activity on the
/// Lock Screen and Dynamic Island; tapping it opens the app.
@main
struct ZangetsuActivityBundle: WidgetBundle {
    var body: some Widget {
        RemoteActivity()
        DownloadActivity()
    }
}

struct RemoteActivity: Widget {
    /// Lock Screen banner plus expanded, compact and minimal Dynamic Island layouts.
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RemoteActivityAttributes.self) { context in
            HStack {
                Image(systemName: "tv")
                VStack(alignment: .leading) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.isStale ? "Open Zangetsu to reconnect" : context.state.episode).font(.caption).lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.up.right.square")
            }
            .padding()
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "tv") }
                DynamicIslandExpandedRegion(.center) {
                    VStack {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.state.episode).font(.caption).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.isStale ? "Open Zangetsu to reconnect" : "Open Zangetsu • TV remote")
                        .font(.caption)
                }
            } compactLeading: {
                Image(systemName: "tv")
            } compactTrailing: {
                Image(systemName: context.isStale ? "arrow.up.right" : context.state.playing ? "play.fill" : "pause.fill")
            } minimal: {
                Image(systemName: "tv")
            }
            .keylineTint(.pink)
        }
    }
}

struct DownloadActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.pink)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.state.subtitle).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Text(context.isStale ? "—" : context.state.percent.map { "\($0)%" } ?? "—")
                        .font(.headline.monospacedDigit())
                }
                progress(context)
                Text(context.isStale ? "Waiting for an update" : context.state.label)
                    .font(.caption)
            }
            .padding()
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.pink)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.isStale ? "—" : context.state.percent.map { "\($0)%" } ?? "—")
                        .font(.headline.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 3) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        Text(context.state.subtitle).font(.caption).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        progress(context)
                        Text(context.isStale ? "Waiting for an update" : context.state.label)
                            .font(.caption)
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.down").foregroundStyle(.pink)
            } compactTrailing: {
                Text(context.isStale ? "—" : context.state.percent.map { "\($0)%" } ?? "—")
                    .font(.caption.monospacedDigit())
            } minimal: {
                Image(systemName: "arrow.down.circle").foregroundStyle(.pink)
            }
            .keylineTint(.pink)
        }
    }

    @ViewBuilder
    private func progress(_ context: ActivityViewContext<DownloadActivityAttributes>) -> some View {
        if let percent = context.state.percent {
            ProgressView(value: Double(percent), total: 100).tint(.pink)
                .opacity(context.isStale ? 0.5 : 1)
        }
    }
}
