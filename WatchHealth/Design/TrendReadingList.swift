import Charts
import Foundation
import SwiftUI

extension View {
    func trendSelection(_ selection: Binding<Date?>, readings: TrendReadings, placement: TrendReadings.Placement) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .frame(width: plot.width, height: plot.height)
                        .gesture(SpatialTapGesture().onEnded { tap in
                            if let date: Date = proxy.value(atX: tap.location.x) {
                                selection.wrappedValue = readings.day(at: date, placement: placement)
                            }
                        })
                        .position(x: plot.midX, y: plot.midY)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

struct TrendReadingList: View {
    let readings: TrendReadings
    @Binding var selection: Date?

    var body: some View {
        let selected = readings.selection(selection)
        VStack(alignment: .leading, spacing: 10) {
            if let selected {
                row(selected).accessibilityElement(children: .combine)
            }
            if let summary = readings.exerciseSummary {
                Text(summary).font(.subheadline.weight(.medium))
                Text("达成情况按当前个人目标回算，不使用系统活动圆环目标。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
            }
            if readings.recorded > 0 {
                Text("轻点图表或选择日期查看读数。缺失日不计入统计，今天仅统计至读取时。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
            } else {
                Text("未读到记录的日期不计入统计，也不判断达成情况。可在“健康”中检查读取权限。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
            }
            DisclosureGroup(readings.exerciseGoal == nil ? "逐日读数" : "锻炼逐日清单") {
                VStack(spacing: 0) {
                    ForEach(Array(readings.rows.reversed())) { item in
                        Divider()
                        Button { selection = item.day } label: {
                            HStack {
                                row(item)
                                if item.day == selected?.day {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(item.day == selected?.day ? .isSelected : [])
                    }
                }
            }
            .font(.subheadline.weight(.medium))
        }
    }

    private func row(_ item: TrendReadings.Row) -> some View {
        let style = Date.FormatStyle().month().day().weekday(.abbreviated).locale(Locale(identifier: "zh_CN"))
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(item.day.formatted(style)) · \(item.valueLabel)").font(.subheadline.bold())
            if let detail = item.detail {
                Text(detail).font(.caption).foregroundStyle(HealthStyle.muted)
            }
        }
        .monospacedDigit().multilineTextAlignment(.leading)
    }
}
