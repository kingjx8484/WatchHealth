import HealthKit
import SwiftUI

struct DetailResponse<Value: Sendable> {
    let request: String
    let result: QueryResult<Value>

    func visible(for current: String) -> QueryResult<Value>? {
        request == current ? result : nil
    }
}

@MainActor
struct DetailList<Content: View>: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dynamicTypeSize) private var typeSize
    let metric: HealthMetric
    let manager: HealthKitManager
    private let content: Content
    @State private var records: DetailResponse<[MetricSample]>?
    @State private var attempt = 0

    init(metric: HealthMetric, manager: HealthKitManager, @ViewBuilder content: () -> Content) {
        self.metric = metric
        self.manager = manager
        self.content = content()
    }

    var body: some View {
        let request = "\(home.revision(for: metric)):\(attempt)"
        List {
            if home.needsAccessGuide || home.snapshots[metric.id]?.isEmpty == true {
                HealthAccessPanel().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            content
            Section(recordsTitle) {
                switch records?.visible(for: request) {
                case .none:
                    ProgressView("正在读取采样…")
                case .some(.empty):
                    Text("暂无可读记录").foregroundStyle(.secondary)
                case .some(.failed):
                    Button("采样读取失败，点击重试") { attempt += 1 }
                case .some(.value(let samples)):
                    ForEach(samples) { sample in
                        if case .electrocardiogram(let recording) = sample.value {
                            NavigationLink(value: DashboardRoute.recording(recording.uuid)) {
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
        .task(id: request) { @MainActor in
            guard !Task.isCancelled else { return }
            records = nil
            let response = await manager.rawSamples(for: metric)
            guard !Task.isCancelled else { return }
            records = DetailResponse(request: request, result: response)
        }
    }

    private var recordsTitle: String {
        if case .electrocardiogram = metric.source { return "心电图记录 · 最近 50 条" }
        return "原始采样 · 最近 50 条"
    }

    private func sampleRow(_ sample: MetricSample) -> some View {
        let parts = MetricFormatter.value(sample.value)
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(MetricFormatter.sampleTime(sample.endDate, includingSeconds: true))
                    .font(.subheadline)
                Text(sample.sourceLabel).font(.caption).foregroundStyle(.secondary)
            }
            if !stacked { Spacer() }
            Text([parts.main, parts.detail].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}
