import HealthKit
import SwiftUI

@MainActor
struct DetailList<Content: View>: View {
    let metric: HealthMetric
    let manager: HealthKitManager
    private let content: Content
    @State private var records: QueryResult<[MetricSample]>?

    init(metric: HealthMetric, manager: HealthKitManager, @ViewBuilder content: () -> Content) {
        self.metric = metric
        self.manager = manager
        self.content = content()
    }

    var body: some View {
        List {
            content
            Section(recordsTitle) {
                switch records {
                case .none:
                    ProgressView("正在读取采样…")
                case .some(.empty):
                    Text("暂无可读记录").foregroundStyle(.secondary)
                case .some(.failed):
                    Button("采样读取失败，点击重试") { Task { await loadRecords() } }
                case .some(.value(let samples)):
                    ForEach(samples) { sample in
                        if case .electrocardiogram(let recording) = sample.value {
                            NavigationLink {
                                ECGDetailView(recording: recording, manager: manager)
                            } label: {
                                ECGRecordRow(recording: recording)
                            }
                        } else {
                            sampleRow(sample)
                        }
                    }
                }
            }
        }
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: metric.id) { await loadRecords() }
    }

    private var recordsTitle: String {
        if case .electrocardiogram = metric.source { return "心电图记录 · 最近 50 条" }
        return "原始采样 · 最近 50 条"
    }

    private func loadRecords() async {
        records = nil
        let response = await manager.rawSamples(for: metric)
        guard !Task.isCancelled else { return }
        records = response
    }

    private func sampleRow(_ sample: MetricSample) -> some View {
        let parts = MetricFormatter.value(sample.value)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(MetricFormatter.sampleTime(sample.endDate, includingSeconds: true))
                    .font(.subheadline)
                Text(sample.sourceName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text([parts.main, parts.detail].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.trailing)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}
