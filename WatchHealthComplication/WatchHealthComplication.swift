#if os(watchOS)
import Foundation
import SwiftUI
import WidgetKit
#if canImport(RelevanceKit)
import RelevanceKit
#else
import AppIntents
#endif

extension WatchSnapshotDisplay: TimelineEntry {
    var relevance: TimelineEntryRelevance? {
        guard let relevanceDuration else { return nil }
        return TimelineEntryRelevance(score: 1, duration: relevanceDuration)
    }
}

private struct RecoveryProvider: TimelineProvider {
    typealias Entry = WatchSnapshotDisplay

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) {
        completion(Entry(date: Date(), snapshot: WatchSnapshotStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        let plan = WatchSnapshotStore.complicationTimeline(at: Date())
        let policy = plan.nextReload.map { TimelineReloadPolicy.after($0) } ?? .never
        completion(Timeline<Entry>(entries: plan.entries, policy: policy))
    }

    #if compiler(>=6.0)
    @available(watchOS 11.0, *)
    func relevance() async -> WidgetRelevance<Void> {
        let plan = WatchComplicationTimeline(snapshot: WatchSnapshotStore.load(), at: Date())
        guard let interval = plan.relevanceInterval else { return WidgetRelevance<Void>([]) }
        let attribute = WidgetRelevanceAttribute<Void>(context: .date(from: interval.start, to: interval.end))
        return WidgetRelevance<Void>([attribute])
    }
    #endif
}

private struct RecoveryComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let entry: WatchSnapshotDisplay
    private var color: Color {
        guard renderingMode == .fullColor, let zone = entry.zone else { return .primary }
        return zone.color
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
                .widgetLabel { Text(entry.dialLabel) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.complicationLabel))
        case .accessoryCorner:
            Text(entry.compactText)
                .fontWeight(.bold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                .foregroundStyle(color).widgetAccentable(entry.score != nil)
                .widgetCurvesContent()
                .widgetLabel { Text(entry.dialLabel) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.complicationLabel))
        case .accessoryRectangular:
            rectangular
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.rectangularLabel))
                .accessibilityValue(Text(entry.timeLabel ?? ""))
        case .accessoryInline:
            Text(typeSize >= .xLarge ? entry.compactInlineText : entry.inlineText)
                .foregroundStyle(color).widgetAccentable(entry.score != nil)
                .lineLimit(1).minimumScaleFactor(0.7).truncationMode(entry.score == nil ? .tail : .head)
                .accessibilityLabel(Text(entry.complicationLabel))
        default:
            Text(entry.scoreText)
        }
    }

    @ViewBuilder
    private var circular: some View {
        if let score = entry.score, typeSize < .xLarge {
            Gauge(value: Double(score), in: 0...100) {
                Text(entry.zone?.rawValue ?? "恢复")
            } currentValueLabel: {
                Text(entry.compactText).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            .gaugeStyle(.accessoryCircular).tint(color).widgetAccentable()
        } else {
            ViewThatFits {
                VStack(spacing: 0) {
                    Text(entry.zone?.rawValue ?? "恢复").font(.caption)
                    Text(entry.compactText).font(.headline).monospacedDigit()
                }.fixedSize()
                Text(entry.compactText).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
            }
            .foregroundStyle(color).widgetAccentable(entry.score != nil)
        }
    }

    private var rectangular: some View {
        ViewThatFits {
            if entry.score != nil, let readings = entry.readings {
                HStack(spacing: showsBackground ? 8 : 4) {
                    VStack(spacing: 0) {
                        Text(entry.compactText).font(showsBackground ? .title2.bold() : .headline)
                        Text(entry.dialLabel)
                    }.foregroundStyle(color).widgetAccentable()
                    VStack(alignment: .leading, spacing: 0) {
                        Text(readings.first)
                        if let second = readings.second { Text(second) }
                        if let timeLabel = entry.timeLabel { Text(timeLabel).foregroundStyle(.secondary) }
                    }
                }.fixedSize()
            }
            rectangularRows(compact: false).fixedSize()
            rectangularRows(compact: true).fixedSize()
            HStack(spacing: 4) {
                compactReading
                if let clock = entry.clockText { Text(clock) }
            }.fixedSize()
            if entry.readings?.compact != nil {
                compactReading.lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else {
                compactReading.minimumScaleFactor(0.55)
            }
        }
        .font(.caption).monospacedDigit().lineLimit(1)
    }

    private var compactReading: some View {
        Text(entry.compactRectangularText).fontWeight(.bold)
            .foregroundStyle(color).widgetAccentable(entry.score != nil)
    }

    private func rectangularRows(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            if entry.score == nil, let readings = entry.readings {
                Text(readings.first).font(.caption.bold())
                if !compact, let second = readings.second { Text(second) }
            } else {
                Text(compact ? entry.compactInlineText : entry.inlineText)
                    .font(compact ? .caption.bold() : .headline)
                    .foregroundStyle(color).widgetAccentable(entry.score != nil)
                if !compact, let summary = entry.summary { Text(summary) }
            }
            if let detail = entry.compactHint ?? (compact ? entry.clockText : entry.timeLabel) {
                Text(detail).foregroundStyle(.secondary)
            }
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
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(red: 0.08, green: 0.19, blue: 0.22), .black],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("今日恢复分")
        .description("查看恢复分和恢复区，矩形还可显示睡眠、压力参考或今日状态。")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
#endif
