import SwiftUI

struct AuthorizationState: Equatable {
    let access: HealthAccess
    let readableCount: Int
    let isRefreshing: Bool
    var hasPendingTypes = false
    var hasReadFailures = false
    var hasSummaryOnly = false

    var connected: Bool { access == .requested && (readableCount > 0 || hasSummaryOnly) }
    var needsGuide: Bool { hasPendingTypes || access != .requested || (!isRefreshing && readableCount == 0) }
    var canRequest: Bool { !isRefreshing && (access == .needsRequest || access == .failed || access == .requested) }
    var requestsAuthorization: Bool { access == .needsRequest || (access == .requested && hasPendingTypes) }
    var finishedRequests: Bool { access == .requested && !hasPendingTypes }
    var showsManagement: Bool { access == .requested && (connected || needsGuide) }
    var showsReadRetry: Bool { access == .requested && hasReadFailures && !isRefreshing }

    func remainingSelection(_ selected: Set<String>, pending: Set<String>) -> Set<String> {
        requestsAuthorization ? selected.intersection(pending) : []
    }

    var status: String {
        switch access {
        case .checking: return "检查中"
        case .unavailable: return "设备不支持"
        case .needsRequest: return "待授权"
        case .requested:
            if hasPendingTypes && hasReadFailures && !isRefreshing { return "部分读取失败" }
            if hasPendingTypes { return "部分待授权" }
            if hasSummaryOnly { return hasReadFailures && !isRefreshing ? "部分读取失败" : "已读到摘要" }
            if connected { return "已连接" }
            if isRefreshing { return "读取中" }
            return hasReadFailures ? "读取失败" : "暂无可读记录"
        case .failed: return "检查失败"
        }
    }

    var message: String {
        switch access {
        case .checking: return "正在检查健康数据读取权限。"
        case .unavailable: return "此设备无法访问健康数据。喝水和慢呼吸仍可在本机记录。"
        case .needsRequest: return "选择允许读取的指标。应用不会向“健康”写入或修改数据。"
        case .requested:
            let found = hasSummaryOnly ? "本次读到健康摘要。" : (connected ? "本次读到 \(readableCount) 种健康记录。" : "")
            if hasPendingTypes {
                let pending = "另有项目待授权，可继续选择读取项目。"
                if isRefreshing { return "正在查询已询问过的项目。" + pending }
                if hasReadFailures { return found + "部分查询失败，请解锁后重试。" + pending }
                return (connected ? found : "已询问过的项目本次未读到记录，无法判断是没有数据还是未开放读取。") + pending
            }
            if hasReadFailures && !isRefreshing {
                return connected ? found + "部分查询失败，请解锁后重试。"
                    : "健康记录读取失败，请解锁设备后重试。"
            }
            if connected { return found + "这不代表已获全部读取权限。未显示的项目可能尚未同步或未开放读取。" }
            return isRefreshing ? "正在从“健康”读取记录。" : "未读到记录。系统不会区分没有数据和没有读取权限。"
        case .failed: return "暂时无法检查权限，请解锁设备后重试。"
        }
    }
}

extension AuthorizationState {
    init(access: HealthAccess, readings: TodayReadings, isRefreshing: Bool, hasPendingTypes: Bool) {
        let count = access == .requested ? readings.readableCount : 0
        let awaitingReport = access == .requested && !hasPendingTypes && count == 0 && readings.dashboard == nil
        self.init(access: access, readableCount: count, isRefreshing: isRefreshing || awaitingReport,
                  hasPendingTypes: access == .requested && hasPendingTypes,
                  hasReadFailures: access == .requested && readings.hasReadFailures,
                  hasSummaryOnly: access == .requested && count == 0 && readings.hasReadableContent)
    }
}

@MainActor
struct AuthorizationCard: View {
    @State private var expanded = false
    let state: AuthorizationState
    var onReadStatus: (() -> Void)? = nil
    let onAction: (Bool) -> Void

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                CardRow {
                    CardHeading(title: "健康权限", symbol: "heart.fill", color: HealthStyle.rose)
                } trailing: {
                    HStack {
                        if state.isRefreshing { ProgressView().controlSize(.small) }
                        StatusBadge(title: state.status, color: state.connected ? HealthStyle.teal : HealthStyle.muted)
                    }
                }
                Text(state.message).font(.body).foregroundStyle(HealthStyle.muted).fixedSize(horizontal: false, vertical: true)
                ReadRequestWarning()
                if state.showsReadRetry {
                    Button { onAction(false) } label: {
                        Label("重试读取健康记录", systemImage: "arrow.clockwise")
                            .font(.headline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 48)
                    }
                    .buttonStyle(.bordered)
                }
                if state.requestsAuthorization || state.access == .failed {
                    requestButton
                }
                if state.showsManagement && (state.connected || state.hasPendingTypes) {
                    DisclosureGroup("管理读取权限", isExpanded: $expanded) {
                        management.padding(.top, 8)
                    }
                    .font(.headline).frame(minHeight: 48)
                } else if state.showsManagement {
                    management
                }
                if let onReadStatus {
                    Divider()
                    Button(action: onReadStatus) {
                        HStack {
                            Label("查看读取状态", systemImage: "list.bullet.clipboard")
                            Spacer()
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }
                        .font(.headline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 50).contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private var management: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("前往“设置” → “隐私与安全性” → “健康”，选择本应用调整权限。返回后会重新读取。")
            Text("有新权限可请求时，系统才会再次显示授权面板。")
            if !state.requestsAuthorization && !state.showsReadRetry { requestButton }
        }
        .font(.subheadline).foregroundStyle(HealthStyle.muted)
    }

    private var requestButton: some View {
        Button { onAction(state.requestsAuthorization) } label: {
            Text(state.requestsAuthorization ? "分步选择读取项目" : "重新检查读取权限")
                .font(.headline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .tint(AppTab.analysis.start)
        .disabled(!state.canRequest)
    }
}
