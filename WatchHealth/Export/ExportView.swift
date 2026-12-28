import Foundation
import HealthKit
import SwiftUI

@MainActor
struct ExportView: View {
    @Environment(HomeModel.self) private var home
    private struct Options: Equatable {
        var range: SampleRange = .week
        var format: ExportFormat = .json
        var selected: Set<String> = []
    }

    let manager: HealthKitManager
    @State private var options = Options()
    @State private var file: ExportFile?
    @State private var job: Task<Void, Never>?
    @State private var message: String?
    private var available: [HealthMetric] { HealthMetric.all.filter { manager.canQuery($0.sampleType) } }

    var body: some View {
        Form {
            if home.needsAccessGuide {
                HealthAccessPanel().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section("导出设置") {
                Picker("时间范围", selection: $options.range) {
                    ForEach(SampleRange.allCases, id: \.self) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                Picker("文件格式", selection: $options.format) {
                    ForEach(ExportFormat.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
            }
            .disabled(job != nil)

            Section {
                if job != nil {
                    ProgressView("正在生成文件…")
                    Button("取消导出", role: .cancel) { job?.cancel() }
                } else {
                    Button("生成 \(options.format.rawValue) 文件", action: generate)
                        .disabled(options.selected.isEmpty)
                    if let file {
                        if file.aggregateCount > 0 {
                            Text("含 \(file.aggregateCount) 条聚合样本，每条仅导出汇总值，不逐点展开。")
                        }
                        ShareLink(item: file.url) {
                            Label("分享文件（\(file.count) 条采样）", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
            } footer: {
                Text("按采样结束时间筛选可读取的记录，含起止时间、指标、值、单位和来源设备。聚合样本按一条记录导出。文件包含个人健康信息，请只分享给信任的接收方。")
            }

            Section("指标 · 已选 \(options.selected.count) 项") {
                Button(options.selected.count == available.count ? "取消全选" : "全选") {
                    options.selected = options.selected.count == available.count ? [] : Set(available.map(\.id))
                }
                .disabled(available.isEmpty)
                ForEach(HealthMetric.all) { metric in
                    let permitted = manager.canQuery(metric.sampleType)
                    Toggle(permitted ? metric.title : "\(metric.title)（待授权）", isOn: selection(for: metric.id))
                        .disabled(!permitted)
                }
            }
            .disabled(job != nil)
        }
        .navigationTitle("导出数据")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: options) { clearFile() }
        .onDisappear {
            job?.cancel()
            clearFile()
        }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(
            get: { options.selected.contains(id) },
            set: { selected in
                if selected { options.selected.insert(id) } else { options.selected.remove(id) }
            }
        )
    }

    private func clearFile() {
        file?.remove()
        file = nil
        message = nil
    }

    private func generate() {
        clearFile()
        let generation = home.generation
        let metrics = available.filter { options.selected.contains($0.id) }
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let output = try await manager.export(metrics: metrics, range: options.range, format: options.format)
                guard !Task.isCancelled, generation == home.generation, home.access == .requested else {
                    output.remove()
                    return
                }
                file = output
            } catch is CancellationError {
                return
            } catch ExportError.empty {
                message = "所选范围内暂无可读记录。"
            } catch {
                message = "导出失败，请检查设备是否已解锁、存储空间是否充足，然后重试。"
            }
        }
    }
}
