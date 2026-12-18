import SwiftUI
import CSCore

// MARK: - 信息前置卡视觉

/// 相机页信息卡的纯视觉部分：48pt 高、毛玻璃底、1pt 白 8% 描边、
/// 10pt 标签 + 13.5pt 单行值 + 右侧 chevron。
///
/// 拆成独立 struct 是因为栏目卡要塞进 `Menu` 的 label——Menu 会接管整块点击，
/// 内部不能再套一层 Button；需要按压反馈的卡由调用方自行包 `Button`。
struct CameraInfoCardVisual: View {
    let title: String
    let value: String
    var valueColor: Color = .white
    var strokeColor: Color = Color.white.opacity(0.08)
    var chevron: String = "chevron.right"

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: CSToken.cardValueSize, weight: .semibold))
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Image(systemName: chevron)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CSToken.text2)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: CSToken.infoCardHeight, maxHeight: CSToken.infoCardHeight)
        .cameraGlass(RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
    }
}

// MARK: - 快门呼吸环

/// 快门外 9pt 处的 1.5pt 橙色圆环：2.4 秒周期从 scale 0.92 / 透明 0.7
/// 扩散到 1.16 / 全透明，单向循环——提示「这里可以按」，又不喧宾夺主。
struct BreathingRing: View {
    let size: CGFloat

    @State private var pulsing = false

    var body: some View {
        Circle()
            .stroke(CSToken.orange, lineWidth: 1.5)
            .frame(width: size + 18, height: size + 18)
            .scaleEffect(pulsing ? 1.16 : 0.92)
            .opacity(pulsing ? 0 : 0.7)
            .onAppear {
                // UI 自动化运行时不启动循环动画，否则界面永远「静不下来」，用例无法点击。
                guard !LaunchFlags.isUITest else { return }
                withAnimation(.easeOut(duration: 2.4).repeatForever(autoreverses: false)) {
                    pulsing = true
                }
            }
            .allowsHitTesting(false)
    }
}

// MARK: - 快门视觉

/// 快门圆：外环 4pt 橙描边 + 白芯 + 橙色外发光；录像中换红环；禁用换灰橙。
/// 视觉与手势分离——点击 / 长按手势由 CameraScreen 挂在 Button 上。
struct ShutterButtonVisual: View {
    let outerSize: CGFloat
    let isRecording: Bool
    let isDisabled: Bool
    /// 必填未填 / 倒计时 / 录像中不显示呼吸环
    let showBreathing: Bool

    var body: some View {
        ZStack {
            if showBreathing {
                BreathingRing(size: outerSize)
            }
            Circle()
                .stroke(ringColor, lineWidth: CSToken.shutterRingWidth)
                .frame(width: outerSize, height: outerSize)
                .shadow(color: glowColor, radius: 18)
            Circle()
                .fill(coreColor)
                .frame(width: outerSize - 18, height: outerSize - 18)
        }
    }

    private var ringColor: Color {
        if isRecording { return CSToken.recordingRed }
        if isDisabled { return CSToken.shutterDisabledRing }
        return CSToken.orange
    }

    private var coreColor: Color {
        isDisabled ? CSToken.shutterDisabledCore : .white
    }

    private var glowColor: Color {
        isDisabled ? .clear : CSToken.orange.opacity(0.55)
    }
}

// MARK: - 工程 / 地点选择器

/// 相机页的工程与地点选择弹层：列出全部工程及其地点。
/// 没有任何工程也能拍（水印如实写「未命名工程」），所以空态只是提示不阻断。
struct ProjectSitePicker: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                let projects = env.projects()
                if projects.isEmpty {
                    ContentUnavailableView(
                        "还没有工程",
                        systemImage: "building.2",
                        description: Text("先到「设置 → 工程」里创建，拍下的影像会挂到工程上；不创建也能直接拍")
                    )
                } else {
                    projectList(projects)
                }
            }
            .navigationTitle("选择工程与地点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        // 相机页的附属弹层：白字列表按深色设计，钉住深色避免浅色主题下看不清。
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func projectList(_ projects: [Project]) -> some View {
        List {
            ForEach(projects) { project in
                Section(project.name) {
                    // 只选工程不选地点：地点由 env 自动切到该工程第一个（或留空）
                    Button {
                        env.selectProject(project.id)
                        dismiss()
                    } label: {
                        HStack {
                            Label("整个工程（不选地点）", systemImage: "building.2")
                                .foregroundStyle(.white)
                            Spacer()
                            if env.currentProject?.id == project.id && env.currentSite == nil {
                                Image(systemName: "checkmark").foregroundStyle(CSToken.orange)
                            }
                        }
                    }
                    ForEach(env.sites(of: project.id)) { site in
                        Button {
                            // 顺序不能反：selectProject 会把地点切到该工程第一个，再覆盖为所选地点
                            env.selectProject(project.id)
                            env.selectSite(site.id)
                            dismiss()
                        } label: {
                            HStack {
                                Label(site.name, systemImage: "mappin.and.ellipse")
                                    .foregroundStyle(.white)
                                Spacer()
                                if env.currentSiteId == site.id {
                                    Image(systemName: "checkmark").foregroundStyle(CSToken.orange)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
