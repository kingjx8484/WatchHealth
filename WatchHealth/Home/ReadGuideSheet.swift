import SwiftUI

@MainActor
struct ReadGuidePresenter: ViewModifier {
    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var phase
    @Binding var isPresented: Bool
    @State private var submission: Set<String> = []

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: submitSelection) {
            ReadGuideSheet { selected in
                guard isPresented, submission.isEmpty else { return }
                submission = selected
                isPresented = false
            }
        }
    }

    private func submitSelection() {
        let selected = submission
        submission.removeAll()
        guard !selected.isEmpty, phase == .active else { return }
        Task { await home.refresh(requesting: selected) }
    }
}

@MainActor
struct ReadRequestWarning: View {
    @Environment(HomeModel.self) private var home

    var body: some View {
        if home.readRequestFailed && home.authorization.requestsAuthorization {
            Text("上次请求未能完成。请解锁手机，再选择需要的项目。")
                .font(.body).foregroundStyle(HealthStyle.rose).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
private struct ReadGuideSheet: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss
    @State private var progress: ReadGuide? = nil
    let submit: (Set<String>) -> Void

    var body: some View {
        let guide = ReadGuide(status: home.readStatus, resuming: progress)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HealthCard {
                        VStack(alignment: .leading, spacing: 16) {
                            switch guide.phase {
                            case .choosing:
                                if let group = guide.current {
                                    Text("第 \(guide.index + 1) 步，共 \(guide.steps.count) 步")
                                        .font(.headline).foregroundStyle(HealthStyle.teal)
                                    heading(group.title)
                                    Text(group.category.purpose).font(.title3)
                                    items(group)
                                    note("仅列出还需询问的项目。选好后，再到系统面板逐项决定是否允许读取。应用不会写入健康数据。")
                                }
                            case .confirm:
                                heading("确认读取项目")
                                ForEach(guide.selected) { group in items(group) }
                                note("只向系统请求以上项目。跳过的类别可在本应用的“设置”中补选。已询问过的项目请到系统设置中管理。")
                            case .skipped:
                                heading("这次先跳过")
                                note("本次不会请求授权。喝水和慢呼吸仍可使用，以后可从“设置”里的“健康权限”继续。")
                            case .noSteps:
                                heading("读取状态")
                                if home.access == .requested {
                                    note("目前没有待询问的项目。要更改已询问项目的读取权限，请前往系统设置中的“健康”。")
                                } else {
                                    note(home.authorization.message)
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    actions(for: guide)
                }
                .foregroundStyle(HealthStyle.ink).padding(20)
            }
            .id(guide.index)
            .background(HealthStyle.canvas)
            .navigationTitle("分步选择")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .onChange(of: home.authorization.finishedRequests, initial: true) { _, finished in
            if finished { dismiss() }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.body).foregroundStyle(HealthStyle.muted)
    }

    private func items(_ group: HealthReadStatus.Group) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(group.items) { item in Text(item.title).font(.body) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        } label: {
            Text("\(group.title) · \(group.items.count) 项").font(.headline)
                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 48)
        }
    }

    @ViewBuilder
    private func actions(for guide: ReadGuide) -> some View {
        switch guide.phase {
        case .choosing:
            action("选入本次请求", primary: true) { progress = guide.choosing(true) }
            action("跳过此类") { progress = guide.choosing(false) }
        case .confirm:
            action("前往系统选择", primary: true) { submit(guide.requestIDs) }
                .disabled(!home.authorization.canRequest || !home.authorization.requestsAuthorization)
        case .skipped, .noSteps:
            action("完成", primary: true) { dismiss() }
        }
        if guide.index > 0 { action("上一步") { progress = guide.goingBack() } }
    }

    private func action(_ title: String, primary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.title3.bold()).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(12)
                .frame(maxWidth: .infinity, minHeight: 54)
                .foregroundStyle(primary ? Color.white : HealthStyle.ink)
                .background(primary ? AppTab.analysis.start : HealthStyle.surface, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}
