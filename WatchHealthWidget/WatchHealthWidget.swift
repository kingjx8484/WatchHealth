#if os(iOS)
import Foundation
import SwiftUI
import WidgetKit

extension WidgetSnapshotDisplay: TimelineEntry {}

private struct HealthWidgetProvider: TimelineProvider {
    typealias Entry = WidgetSnapshotDisplay

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) {
        let snapshot = try? WidgetSnapshotStore.shared?.load()
        completion(Entry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        do {
            let snapshot = try WidgetSnapshotStore.shared?.load()
            completion(Timeline(entries: Entry.timeline(snapshot: snapshot, at: Date()), policy: .never))
        } catch {
            let now = Date()
            completion(Timeline(entries: [Entry(date: now)], policy: .after(now.addingTimeInterval(3600))))
        }
    }
}

private struct HealthWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var labelSize: CGFloat = 17
    let entry: WidgetSnapshotDisplay

    private var layout: AnyLayout {
        if family == .systemMedium { return AnyLayout(HStackLayout(spacing: 8)) }
        return AnyLayout(VStackLayout(spacing: family == .systemLarge ? 10 : 0))
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let large = family == .systemLarge
            let small = family == .systemSmall
            let labelLimit = large ? geometry.size.width * 0.125 : height * (small ? 0.13 : 0.17)
            let numberLimit: CGFloat = large ? 0.18 : (small ? 0.22 : 0.35)
            let label = min(labelSize * (large ? 1.25 : 1), labelLimit)
            let number = min(numberSize * (large ? 1.2 : 1), height * numberLimit)
            VStack(alignment: .leading, spacing: 0) {
                if let readings = entry.readings {
                    layout {
                        metric("恢复分", symbol: "heart.fill", value: readings.recoveryScore.map { String($0) },
                               labelSize: label, numberSize: number)
                        metric(readings.sleepOngoing ? "睡眠暂计" : "睡眠", symbol: "moon.fill", value: readings.sleepText,
                               labelSize: label, numberSize: number)
                        metric("步数", symbol: "figure.walk", value: readings.steps.map { String($0) },
                               labelSize: label, numberSize: number)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.notice ?? "暂无数据").font(.system(size: number, weight: .bold))
                        Text("打开应用刷新").font(.system(size: label, weight: .semibold)).foregroundStyle(.teal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                HStack(spacing: 4) {
                    if !small, entry.readings != nil {
                        Text("今日概览").fontWeight(.semibold)
                        Spacer(minLength: 2)
                    }
                    Text(entry.timeLabel).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.system(size: label))
                .padding(.top, large ? 12 : 0)
            }
            .lineLimit(1).minimumScaleFactor(0.5)
            .frame(width: geometry.size.width, height: height)
        }
    }

    private func metric(_ title: String, symbol: String, value: String?, labelSize: CGFloat, numberSize: CGFloat) -> some View {
        let large = family == .systemLarge
        let label = Text(title).font(.system(size: labelSize, weight: .medium)).foregroundStyle(.secondary)
        let number = Text(value ?? "—").font(.system(size: numberSize, weight: .bold, design: .rounded)).monospacedDigit()
        return Group {
            if family == .systemMedium {
                VStack(alignment: .leading, spacing: 4) {
                    label
                    number
                }
            } else {
                HStack(spacing: large ? 8 : 2) {
                    if large && labelSize <= 24 {
                        Image(systemName: symbol).foregroundStyle(.teal).font(.system(size: labelSize))
                    }
                    label
                    Spacer(minLength: 0)
                    number
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, large ? 12 : 0)
        .background(Color.teal.opacity(large ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title)，\(value ?? "暂无记录")"))
    }
}

@main
struct WatchHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotStore.kind, provider: HealthWidgetProvider()) { entry in
            HealthWidgetView(entry: entry)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .privacySensitive()
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color.teal.opacity(0.14), Color.teal.opacity(0.02)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("今日健康概览")
        .description("查看恢复分、睡眠时长与今日步数，轻点打开应用刷新。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
#endif
