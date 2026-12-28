import SwiftUI

struct AuthorizationState: Equatable {
    let access: HealthAccess
    let readableCount: Int
    let isRefreshing: Bool
    var hasPendingTypes = false
    var hasReadFailures = false

    var connected: Bool { access == .requested && readableCount > 0 }
    var needsGuide: Bool { hasPendingTypes || access != .requested || (!isRefreshing && !connected) }
    var canRequest: Bool { !isRefreshing && (access == .needsRequest || access == .failed || access == .requested) }
    var requestsAuthorization: Bool { access == .needsRequest || (access == .requested && hasPendingTypes) }

    var status: String {
        switch access {
        case .checking: return "检查中"
        case .unavailable: return "设备不支持"
        case .needsRequest: return "待授权"
        case .requested:
            if hasPendingTypes && hasReadFailures && !isRefreshing { return "部分读取失败" }
            if hasPendingTypes { return "部分待授权" }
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
            if hasPendingTypes && hasReadFailures && !isRefreshing {
                return "部分查询失败，请解锁后下拉重试。另有项目待授权，可继续选择读取项目。"
            }
            if hasPendingTypes { return "有项目尚待确认，已询问过的项目仍可读取。可继续选择允许读取的项目。" }
            if hasReadFailures && !isRefreshing {
                return connected ? "本次读到 \(readableCount) 种健康记录，部分查询失败，请解锁后下拉重试。"
                    : "健康记录读取失败，请解锁设备后下拉重试。"
            }
            if connected { return "本次读到 \(readableCount) 种健康记录，不代表已获全部读取权限。未显示的项目可能尚未同步或未开放读取。" }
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
                  hasReadFailures: access == .requested && readings.hasReadFailures)
    }
}

struct AuthorizationCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false
    let state: AuthorizationState
    var onReadStatus: (() -> Void)? = nil
    let onAction: () -> Void

    var body: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                layout {
                    CardHeading(title: "健康权限", symbol: "heart.fill", color: HealthStyle.rose)
                    if typeSize < .xxLarge { Spacer(minLength: 4) }
                    HStack {
                        if state.isRefreshing { ProgressView().controlSize(.small) }
                        StatusBadge(title: state.status, color: state.connected ? HealthStyle.teal : HealthStyle.muted)
                    }
                }
                Text(state.message).font(.subheadline).foregroundStyle(HealthStyle.muted)
                if state.hasPendingTypes {
                    requestButton
                } else if state.connected {
                    DisclosureGroup("管理读取权限", isExpanded: $expanded) {
                        management.padding(.top, 8)
                    }
                    .font(.subheadline.weight(.semibold))
                } else if state.access == .requested && state.needsGuide {
                    management
                } else if state.access == .needsRequest || state.access == .failed {
                    requestButton
                }
                if let onReadStatus {
                    Divider()
                    Button(action: onReadStatus) {
                        HStack {
                            Label("查看读取状态", systemImage: "list.bullet.clipboard")
                            Spacer()
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private var management: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("打开系统“设置” → “隐私与安全性” → “健康”，选择本应用，按需开启读取权限。返回后会重新读取。")
            Text("只有新增可请求的权限时，系统才会再次显示授权面板。")
            requestButton
        }
        .font(.footnote).foregroundStyle(HealthStyle.muted)
    }

    private var requestButton: some View {
        Button(action: onAction) {
            Text(state.requestsAuthorization ? "请求读取授权" : "重新检查读取权限")
                .font(.subheadline.bold()).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .tint(AppTab.analysis.start)
        .disabled(!state.canRequest)
    }
}
