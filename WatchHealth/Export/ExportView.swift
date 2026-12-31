import Foundation
import HealthKit
import SwiftUI

@MainActor
struct ExportView: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var scenePhase
    let manager: HealthKitManager
    @Binding var options: ExportOptions
    @State private var job: Task<Void, Never>?
    @State private var message: String?
    private var availableIDs: Set<String> {
        Set(HealthMetric.all.filter { manager.canQuery($0.sampleType) }.map(\.id))
    }

    private var request: ExportRequest? {
        guard home.reportRequest(active: scenePhase == .active) != nil else { return nil }
        return ExportRequest(options: options, available: availableIDs, revision: { home.revision(for: $0) })
    }

    var body: some View {
        let available = availableIDs
        let selected = options.enabledIDs(among: available)
        Form {
            if home.needsAccessGuide {
                HealthAccessPanel().disabled(job != nil).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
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
                .modifier(AdaptivePickerLayout())
            }
            .disabled(job != nil)

            Section {
                if job != nil {
                    ProgressView(home.exports.prepared == nil ? "正在生成文件…" : "正在核对读取权限…")
                    Button("取消导出", role: .cancel) {
                        job?.cancel()
                        clearFile()
                    }
                } else {
                    Button("生成 \(options.format.rawValue) 文件", action: generate)
                        .disabled(selected.isEmpty || home.exports.sharing != nil)
                    if let file = home.exports.prepared {
                        if file.aggregateCount > 0 {
                            Text("含 \(file.aggregateCount) 条聚合样本，每条仅导出汇总值，不逐点展开。")
                        }
                        Button { share(file) } label: {
                            Label("分享文件（\(file.count) 条采样）", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
            } footer: {
                Text("按采样结束时间筛选可读取的记录，含起止时间、指标、值、单位和来源设备。聚合样本按一条记录导出。文件包含个人健康信息，请只分享给信任的接收方。")
            }

            Section("指标 · 已选 \(selected.count) 项") {
                Button(selected == available ? "取消全选" : "全选") {
                    options.selected = selected == available ? [] : available
                }
                .disabled(available.isEmpty)
                ForEach(HealthMetric.all) { metric in
                    let permitted = available.contains(metric.id)
                    let binding = permitted ? selection(for: metric.id) : .constant(false)
                    Toggle(permitted ? metric.title : "\(metric.title)（待授权）", isOn: binding)
                        .disabled(!permitted)
                }
            }
            .disabled(job != nil)
        }
        .navigationTitle("导出数据")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: request) {
            job?.cancel()
            clearFile()
        }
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
        home.exports.discardPrepared()
        message = nil
    }

    private func share(_ file: ExportFile) {
        guard let request else { return }
        job = Task { @MainActor in
            defer { job = nil }
            let readable = await manager.canShare(file)
            guard !Task.isCancelled, home.exports.prepared?.id == file.id else { return }
            guard readable, request == self.request, home.exports.beginSharing(id: file.id) else {
                clearFile()
                message = "无法确认文件中的记录仍可读取，请刷新后重新导出。"
                return
            }
        }
    }

    private func generate() {
        clearFile()
        guard let request else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let output = try await manager.export(metrics: request.metrics, range: request.options.range,
                                                      format: request.options.format)
                guard !Task.isCancelled, request == self.request else {
                    output.remove()
                    return
                }
                home.exports.prepare(output)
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
