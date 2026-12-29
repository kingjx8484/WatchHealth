import Charts
import Foundation
import HealthKit
import SwiftUI

struct ECGRecordRow: View {
    let recording: HKElectrocardiogram

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("开始：\(MetricFormatter.sampleTime(recording.startDate, includingSeconds: true))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let end = MetricFormatter.recordingEndLabel(start: recording.startDate, end: recording.endDate) {
                Text(end).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(MetricFormatter.ecgClassification(recording.classification))
                .font(.title2.bold())
            Text("平均心率：\(MetricFormatter.ecgHeartRate(recording))")
                .font(.title3.weight(.medium))
        }
        .monospacedDigit()
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct ECGDetailView: View {
    @Environment(HomeModel.self) private var home
    let identifier: UUID
    let manager: HealthKitManager
    @State private var record: DetailResponse<HKElectrocardiogram>?
    @State private var waveform: DetailResponse<ECGWaveform>?
    @State private var attempt = 0

    var body: some View {
        let request = "\(home.revision(for: .ecg)):\(identifier):\(attempt)"
        List {
            switch record?.visible(for: request) {
            case .none: ProgressView("正在读取心电图…")
            case .some(.empty): Text("暂无可读的心电图记录，记录可能已移除或未开放读取。").foregroundStyle(.secondary)
            case .some(.failed): Button("读取失败，点击重试") { attempt += 1 }
            case .some(.value(let recording)):
                Section("记录信息") {
                    ECGRecordRow(recording: recording)
                    LabeledContent("来源", value: recording.sourceRevision.source.name)
                }
                Section("心电图波形 · 类似 I 导联") {
                    waveformContent(for: request)
                }
            }
        }
        .navigationTitle("心电图详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: request) { await loadWaveform(for: request) }
    }

    @ViewBuilder
    private func waveformContent(for request: String) -> some View {
        switch waveform?.visible(for: request) {
        case .none: ProgressView("正在读取电压…")
        case .some(.empty): Text("这条记录没有可读的电压数据").foregroundStyle(.secondary)
        case .some(.failed): Button("波形读取失败，点击重试") { attempt += 1 }
        case .some(.value(let data)): ECGWaveformChart(data: data).equatable()
        }
    }

    private func loadWaveform(for request: String) async {
        guard !Task.isCancelled else { return }
        record = nil
        waveform = nil
        let current = await manager.recording(with: identifier)
        guard !Task.isCancelled else { return }
        record = DetailResponse(request: request, result: current)
        guard case .value(let recording) = current else { return }
        let response = await manager.waveform(for: recording)
        guard !Task.isCancelled else { return }
        waveform = DetailResponse(request: request, result: response)
    }
}

private struct ECGWaveformChart: View, Equatable {
    let data: ECGWaveform

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("电压（毫伏）")
            Chart(data.points) { point in
                if data.points.count == 1 {
                    PointMark(x: .value("时间（秒）", point.seconds), y: .value("电压（毫伏）", point.millivolts))
                        .foregroundStyle(HealthStyle.rose)
                } else {
                    LineMark(x: .value("时间（秒）", point.seconds), y: .value("电压（毫伏）", point.millivolts))
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                        .foregroundStyle(HealthStyle.rose)
                }
            }
            .chartScrollableAxes(.horizontal)
            .chartXVisibleDomain(length: 5.0)
            .frame(height: 230)
            .accessibilityLabel("心电图波形，横轴为时间，单位秒，纵轴为电压，单位毫伏")
            Text("时间（秒） · 左右滑动查看波形")
            if data.originalCount > data.points.count {
                Text("原始 \(data.originalCount) 点，抽稀显示 \(data.points.count) 点。")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.vertical, 8)
    }
}
