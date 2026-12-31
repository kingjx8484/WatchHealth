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
    @State private var filter = TrendReadings.ExerciseFilter.all

    var body: some View {
        let selected = readings.selection(selection)
        VStack(alignment: .leading, spacing: 14) {
            if let selected {
                row(selected, prominent: true).accessibilityElement(children: .combine)
                if readings.exerciseGoal != nil {
                    ExerciseHeartRateView(day: selected.exerciseDay)
                }
            }
            if let summary = readings.exerciseSummary {
                Text(summary).font(.headline)
            }
            if readings.recorded > 0 {
                Text("点图可选日期。缺日不计，今天截至读取时。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            } else {
                Text("未读到记录的日期不计入统计，也不判断达成情况。可在“健康”中检查读取权限。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
            DisclosureGroup(readings.exerciseGoal == nil ? "逐日读数" : "锻炼逐日清单") {
                let visible = readings.rows(matching: filter)
                VStack(spacing: 0) {
                    if readings.exerciseGoal != nil {
                        Text("按当前个人目标回算，不使用系统活动圆环目标。")
                            .font(.footnote).foregroundStyle(HealthStyle.muted).padding(.top, 8)
                        Picker("筛选锻炼日期", selection: $filter) {
                            ForEach(TrendReadings.ExerciseFilter.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }.pickerStyle(.menu)
                        Text("仅筛选清单：\(visible.count) / \(readings.rows.count) 天符合条件。")
                            .font(.footnote).foregroundStyle(HealthStyle.muted).padding(.bottom, 8)
                        if visible.isEmpty {
                            Text("没有符合条件的日期。").font(.body).padding(.vertical, 8)
                        } else if let selected, !visible.contains(where: { $0.day == selected.day }) {
                            Text("图表选中日不在筛选结果中。").font(.footnote).padding(.bottom, 8)
                        }
                    }
                    ForEach(visible.reversed()) { item in
                        Divider()
                        Button { selection = item.day } label: {
                            HStack {
                                row(item)
                                if item.day == selected?.day {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(item.day == selected?.day ? .isSelected : [])
                    }
                }
            }
            .font(.headline)
        }
        .onChange(of: readings.rows.map(\.day)) { filter = .all }
        .onChange(of: readings.exerciseGoal == nil) { filter = .all }
    }

    private func row(_ item: TrendReadings.Row, prominent: Bool = false) -> some View {
        let style = Date.FormatStyle().month().day().weekday(.abbreviated).locale(Locale(identifier: "zh_CN"))
        return VStack(alignment: .leading, spacing: 8) {
            if prominent, let reading = item.reading {
                Text(item.day.formatted(style)).font(.headline)
                ReadingLine(value: reading.number, unit: reading.detail)
            } else {
                Text("\(item.day.formatted(style)) · \(item.valueLabel)").font(.title3.bold())
            }
            if let detail = item.detail {
                Text(detail).font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
        .monospacedDigit().multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}
