import Foundation
import SwiftUI
import WidgetKit

extension WatchSnapshotDisplay: TimelineEntry {}

private struct RecoveryProvider: TimelineProvider {
    typealias Entry = WatchSnapshotDisplay

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) {
        completion(Entry(date: Date(), snapshot: WatchSnapshotStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        let now = Date()
        let entries = Entry.timeline(snapshot: WatchSnapshotStore.load(), at: now)
        completion(Timeline<Entry>(entries: entries, policy: .after(now.addingTimeInterval(3600))))
    }
}

private struct RecoveryComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchSnapshotDisplay

    var body: some View {
        switch family {
        case .accessoryCircular:
            if let score = entry.score {
                Gauge(value: Double(score), in: 0...100) {
                    Text("恢复")
                } currentValueLabel: {
                    Text("\(score)")
                }
                .gaugeStyle(.accessoryCircular).tint(.mint)
                .accessibilityLabel(Text(entry.scoreText))
            } else {
                VStack(spacing: 0) {
                    Text("恢复").font(.caption2)
                    Text(entry.compactText).font(.caption).lineLimit(1).minimumScaleFactor(0.65)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(Text(entry.scoreText))
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(entry.scoreText, systemImage: "heart.fill").font(.headline).widgetAccentable()
                if let updatedAt = entry.updatedAt {
                    Text("更新于 \(updatedAt, format: .dateTime.hour().minute())")
                } else {
                    Text("请在手机上刷新")
                }
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        case .accessoryInline:
            Text(entry.scoreText)
        default:
            Text(entry.scoreText)
        }
    }
}

@main
struct WatchHealthComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchSnapshotStore.widgetKind, provider: RecoveryProvider()) { entry in
            RecoveryComplicationView(entry: entry)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .privacySensitive()
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("今日恢复分")
        .description("查看手机同步的今日恢复分。")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
