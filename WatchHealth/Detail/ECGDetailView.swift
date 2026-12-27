import Charts
import HealthKit
import SwiftUI

struct ECGRecordRow: View {
    let recording: HKElectrocardiogram

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MetricFormatter.sampleTime(recording.startDate, includingSeconds: true))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(MetricFormatter.ecgClassification(recording.classification))
                .font(.headline)
            Text("平均心率：\(MetricFormatter.ecgHeartRate(recording))")
                .font(.subheadline)
        }
        .monospacedDigit()
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct ECGDetailView: View {
    let recording: HKElectrocardiogram
    let manager: HealthKitManager
    @State private var waveform: QueryResult<ECGWaveform>?

    var body: some View {
        List {
            Section("记录信息") {
                ECGRecordRow(recording: recording)
                LabeledContent("来源", value: recording.sourceRevision.source.name)
            }
            Section("心电图波形 · 类似 I 导联") {
                switch waveform {
                case .none:
                    ProgressView("正在读取电压…")
                case .some(.empty):
                    Text("这条记录没有可读的电压数据").foregroundStyle(.secondary)
                case .some(.failed):
                    Button("波形读取失败，点击重试") { Task { await loadWaveform() } }
                case .some(.value(let data)):
                    waveformChart(data)
                }
            }
        }
        .navigationTitle("心电图详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: recording.uuid) { await loadWaveform() }
    }

    private func loadWaveform() async {
        waveform = nil
        let response = await manager.waveform(for: recording)
        guard !Task.isCancelled else { return }
        waveform = response
    }

    private func waveformChart(_ data: ECGWaveform) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("电压（mV）")
            Chart(data.points) { point in
                if data.points.count == 1 {
                    PointMark(x: .value("时间（秒）", point.seconds), y: .value("电压（mV）", point.millivolts))
                        .foregroundStyle(.pink)
                } else {
                    LineMark(x: .value("时间（秒）", point.seconds), y: .value("电压（mV）", point.millivolts))
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                        .foregroundStyle(.pink)
                }
            }
            .chartScrollableAxes(.horizontal)
            .chartXVisibleDomain(length: 5.0)
            .frame(height: 230)
            Text("时间（秒） · 左右滑动查看波形")
            if data.originalCount > data.points.count {
                Text("原始 \(data.originalCount) 点，抽稀显示 \(data.points.count) 点。")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 8)
    }
}
