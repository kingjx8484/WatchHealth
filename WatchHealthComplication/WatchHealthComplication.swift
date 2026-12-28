#if os(watchOS)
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
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: WatchSnapshotDisplay

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.complicationLabel))
        case .accessoryRectangular:
            ViewThatFits {
                rectangular(compact: false).fixedSize()
                rectangular(compact: true).fixedSize()
                HStack(spacing: 4) {
                    Text(entry.compactText).fontWeight(.bold).widgetAccentable()
                    if let updatedAt = entry.updatedAt {
                        Text(updatedAt, format: .dateTime.hour().minute())
                    }
                }
                .font(.caption2).monospacedDigit().fixedSize()
                Text(entry.compactText).font(.caption2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(entry.complicationLabel))
            .accessibilityValue(updateLabel)
        case .accessoryInline:
            Text(typeSize >= .xLarge ? entry.compactInlineText : entry.scoreText)
                .lineLimit(1).truncationMode(entry.score == nil ? .tail : .head)
                .accessibilityLabel(Text(entry.complicationLabel))
        default:
            Text(entry.scoreText)
        }
    }

    @ViewBuilder
    private var circular: some View {
        if let score = entry.score, typeSize < .xLarge {
            Gauge(value: Double(score), in: 0...100) {
                Text("恢复")
            } currentValueLabel: {
                Text("\(score)").monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            .gaugeStyle(.accessoryCircular).tint(.mint)
        } else {
            ViewThatFits {
                VStack(spacing: 0) {
                    Text("恢复").font(.caption2)
                    Text(entry.compactText).font(.caption).monospacedDigit()
                }.fixedSize()
                Text(entry.compactText).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }

    private var updateLabel: Text {
        guard let updatedAt = entry.updatedAt else { return Text("") }
        return Text("更新于 \(updatedAt, format: .dateTime.hour().minute())")
    }

    private func rectangular(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            if compact {
                Text(entry.scoreText).font(.caption.bold()).widgetAccentable()
            } else {
                Label(entry.scoreText, systemImage: "heart.fill").font(.headline).widgetAccentable()
            }
            if let notice = entry.notice {
                Text(notice.complicationHint)
            } else if compact, let updatedAt = entry.updatedAt {
                Text(updatedAt, format: .dateTime.hour().minute())
            } else {
                updateLabel
            }
        }
        .font(compact ? .caption2 : .caption).lineLimit(1).monospacedDigit()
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
#endif
