import SwiftUI

struct AuthorizationCard: View {
    let access: HealthAccess
    let readableCount: Int
    let isRefreshing: Bool
    let onAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.teal)
                    .accessibilityHidden(true)
                Text(title).font(.headline)
                Spacer()
                if isRefreshing { ProgressView() }
            }
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if access == .needsRequest || access == .failed {
                Button(action: onAction) {
                    Text(access == .needsRequest ? "请求读取授权" : "重试")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRefreshing)
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var title: String {
        switch access {
        case .checking: return "正在检查健康数据访问状态"
        case .unavailable: return "健康数据不可用"
        case .needsRequest: return "选择要读取的健康数据"
        case .requested:
            return readableCount > 0 ? "已读取 \(readableCount) 项指标" : "已请求读取权限"
        case .failed: return "暂时无法确认访问状态"
        }
    }

    private var message: String {
        switch access {
        case .checking: return "正在连接“健康”App。"
        case .unavailable: return "此设备不支持访问 HealthKit。"
        case .needsRequest: return "从“健康”读取 Apple Watch 等来源的记录，仅在本机显示，不写入数据。"
        case .requested:
            return "缺少记录时，请确认数据已同步，或在“健康”App 中检查 WatchHealth 的读取权限。"
        case .failed: return "请解锁设备并重试，也可以在“健康”App 中检查访问权限。"
        }
    }
}
