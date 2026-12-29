import SwiftUI
import UIKit

@MainActor
struct WeeklyReportSheet: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selected: Set<AnalysisMetric> = []
    @State private var opened = Date()
    @State private var checking = false
    @State private var error: String?
    @State private var sharing: WeeklyImage?
    let history: AnalysisHistory
    let request: ReportRequest

    var body: some View {
        let preview = WeeklyReport(history: history, selected: selected, calendar: request.calendar)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("选择要分享的指标").font(.headline)
                    Text("只分享勾选项的中位数和有效天数，不含原始采样或设备信息。图片含健康信息，请确认接收人。预览 5 分钟内有效。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(AnalysisMetric.allCases, id: \.self) { metric in
                        if let reason = WeeklyReport.unavailableReason(for: metric, history: history) {
                            Text("\(metric.rawValue) · \(reason)").font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Toggle(metric.rawValue, isOn: Binding(get: { selected.contains(metric) }, set: { enabled in
                                if enabled { selected.insert(metric) } else { selected.remove(metric) }
                            }))
                        }
                    }
                    Divider()
                    if let preview {
                        Text("图片预览").font(.headline)
                        WeeklyGraphic(report: preview).privacySensitive()
                        Button { checking = true } label: {
                            Label(checking ? "正在复核读数…" : "分享图片", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Text("请至少选择一项以预览。")
                    }
                }
                .padding().disabled(checking || error != nil)
            }
            .navigationTitle("近 7 天分享图").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .sheet(item: $sharing, onDismiss: { dismiss() }) { item in
                WeeklyImageSheet(image: item.image) { sharing = nil }
            }
            .alert("暂时无法分享", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("返回分析") { dismiss() }
            } message: { Text(error ?? "") }
            .task(id: checking) {
                if checking, let preview { await share(preview) }
            }
            .task {
                do { try await Task.sleep(for: .seconds(WeeklyReport.lifetime)) } catch { return }
                if sharing == nil { dismiss() }
            }
        }
    }

    private func canShare(_ preview: WeeklyReport, using readings: AnalysisHistory) -> Bool {
        let now = Date()
        let calendar = Calendar.current
        return request == home.reportRequest(active: phase == .active, at: now, calendar: calendar, scope: .analysis)
            && preview.matches(readings, opened: opened, at: now, calendar: calendar)
    }

    private func share(_ preview: WeeklyReport) async {
        defer {
            checking = false
            if error != nil { selected.removeAll() }
        }
        guard var manager = home.manager else { dismiss(); return }
        let expired = "读数已变化、无法读取或预览已过期，请下拉刷新后重新选择。"
        guard canShare(preview, using: history) else { error = expired; return }
        let status = await manager.accessStatus()
        guard !Task.isCancelled else { return }
        guard status.access == .requested else { error = "请重新检查健康读取权限。"; return }
        manager.readAuthorization = status
        let refreshed = await manager.analysisHistory(at: history.readAt, calendar: request.calendar, including: selected)
        guard !Task.isCancelled else { return }
        guard canShare(preview, using: refreshed) else { error = expired; return }
        let graphic = WeeklyGraphic(report: preview).environment(\.dynamicTypeSize, .large)
            .frame(width: 360).fixedSize(horizontal: false, vertical: true)
        let renderer = ImageRenderer(content: graphic)
        renderer.scale = 3
        guard let image = renderer.uiImage else { error = "图片生成失败，请稍后重试。"; return }
        guard !Task.isCancelled, canShare(preview, using: refreshed) else { error = expired; return }
        sharing = WeeklyImage(image: image)
    }
}

private struct WeeklyGraphic: View {
    let report: WeeklyReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("近 7 天").font(.largeTitle.bold())
            Text(report.rangeLabel).font(.subheadline)
            Text("每日读数中位数").font(.headline).foregroundStyle(.mint)
            ForEach(report.rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.metric.rawValue).font(.headline)
                    ReadingLine(value: MetricFormatter.trendNumber(row.median), unit: row.metric.unit, unitColor: .white)
                    Text(row.coverage).font(.subheadline)
                }
            }
            Text(report.note).font(.footnote)
        }
        .monospacedDigit().foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.09, green: 0.16, blue: 0.26))
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .accessibilityElement(children: .ignore).accessibilityLabel(report.accessibilityText)
    }
}

private struct WeeklyImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct WeeklyImageSheet: UIViewControllerRepresentable {
    let image: UIImage
    let completion: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in completion() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
