import SwiftUI
import CSCore

// MARK: - CameraScreen 的控制层（顶栏 / 快门行 / 栏目条 / 横竖屏布局）

extension CameraScreen {
    // MARK: - 控制层

    /// 控件层。竖屏与横屏共用最外层读到的取景框几何与安全区——
    /// 本页根布局已经忽略安全区，嵌套的几何读取拿到的安全区会是 0，不能再用。
    @ViewBuilder func controlLayer(_ layout: CameraFrameLayout) -> some View {
        if isLandscape {
            landscapeControls(layout)
        } else {
            portraitControls(layout)
        }
    }

    /// 竖屏：顶栏 → 拍摄信息胶囊 → （成片画面）→ 快门行 → 栏目条。
    /// 画面上只叠两样东西：录像计时（贴画面上缘居中）与变焦徽章（画面右缘居中），
    /// 都避开水印块与二维码所在的角。本页根布局忽略安全区，所以这里按安全区留白。
    private func portraitControls(_ layout: CameraFrameLayout) -> some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                contextPillRow
                    .padding(.top, 8)
                Spacer(minLength: 0)
                shutterRow
                    .padding(.bottom, 14)
                categoryBar
                    .padding(.bottom, 8)
            }
            .padding(.top, layout.insets.top)
            .padding(.bottom, layout.insets.bottom)

            if camera.isRecording {
                recordingBar
                    .position(x: layout.photoRect.midX, y: layout.photoRect.minY + 29)
            }

            // 变焦徽章：叠在画面右缘、垂直居中——水印块与二维码都不在这个位置。
            VStack(spacing: 6) {
                ForEach(camera.zoomStepTargets, id: \.self) { target in
                    zoomBadge(target: target)
                }
            }
            .position(
                x: layout.photoRect.maxX - 8 - CSToken.zoomBadgeDiameter / 2,
                y: layout.photoRect.midY
            )
        }
    }

    /// 拍摄信息胶囊行：检查项 · 工程 · 地点，点开编辑面板。
    private var contextPillRow: some View {
        CameraContextPill(
            itemText: itemDisplayValue,
            isItemMissing: itemMissingRequired,
            projectName: env.currentProject?.name ?? "未命名工程",
            siteName: env.currentSite?.name ?? "未选择地点",
            maxWidth: .infinity
        ) {
            showContextSheet = true
        }
        .padding(.horizontal, 12)
    }

    /// 横屏：成片居中，画面上不压任何常驻控件——
    /// - 上方窄带：最近一张 · 拍摄信息胶囊 · 录像计时；
    /// - 左侧黑边：工具竖排 + 变焦横排；
    /// - 右侧黑边：快拍 · 快门 · 录像；
    /// - 下方窄带：九栏目。
    ///
    /// 以前横屏把竖屏的四张信息卡横着铺满取景器上方，再加上 150pt 宽的拍摄方式
    /// 胶囊挤在右缘，画面被挤得只剩中间一块（真机反馈「界面臃肿」）。
    private func landscapeControls(_ layout: CameraFrameLayout) -> some View {
        let photo = layout.photoRect
        let leadingBand = layout.landscapeLeadingBand
        let trailingBand = layout.landscapeTrailingBand
        return ZStack {
            HStack(spacing: 10) {
                recentThumbnail
                Spacer(minLength: 8)
                CameraContextPill(
                    itemText: itemDisplayValue,
                    isItemMissing: itemMissingRequired,
                    projectName: env.currentProject?.name ?? "未命名工程",
                    siteName: env.currentSite?.name ?? "未选择地点"
                ) {
                    showContextSheet = true
                }
                Spacer(minLength: 8)
                if camera.isRecording {
                    recordingBar
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, layout.insets.top + 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            VStack(spacing: 10) {
                VStack(spacing: 6) {
                    toolbarButton(identifier: "camera.toolbar.flash", icon: flashIcon, enabled: isCameraReady, size: 36) {
                        camera.cycleFlashMode()
                    }
                    toolbarButton(identifier: "camera.toolbar.lens", icon: "arrow.triangle.2.circlepath.camera", enabled: isCameraReady, size: 36) {
                        camera.toggleLens()
                    }
                    toolbarButton(
                        identifier: "camera.toolbar.torch",
                        icon: camera.torchOn ? "bolt.fill" : "flashlight.off.fill",
                        tint: camera.torchOn ? CSToken.yellow : .white,
                        enabled: isCameraReady,
                        size: 36
                    ) {
                        camera.setTorch(on: !camera.torchOn)
                    }
                    toolbarButton(identifier: "camera.toolbar.aspect", text: camera.aspect.title, enabled: isCameraReady, size: 36) {
                        camera.setAspect(camera.aspect == .ratio4_3 ? .ratio16_9 : .ratio4_3)
                    }
                    moreMenu
                }
                HStack(spacing: 6) {
                    ForEach(camera.zoomStepTargets, id: \.self) { target in
                        zoomBadge(target: target)
                    }
                }
            }
            .frame(width: leadingBand, height: photo.height)
            .position(x: layout.insets.leading + leadingBand / 2, y: photo.midY)

            VStack(spacing: 12) {
                modeCircle(symbol: "bolt.fill", label: "快拍", identifier: "camera.quick") {
                    quickTapped()
                }
                .disabled(!canQuickOrRecord)
                shutterButton
                modeCircle(symbol: "record.circle", label: "录像", identifier: "camera.record") {
                    toggleRecordButton()
                }
                .disabled(!canQuickOrRecord)
            }
            .opacity(itemMissingRequired ? 0.38 : 1)
            .frame(width: trailingBand, height: photo.height)
            .position(x: photo.maxX + trailingBand / 2, y: photo.midY)

            categoryBar
                .padding(.leading, layout.insets.leading)
                .padding(.trailing, 8)
                .frame(width: max(0, photo.maxX - layout.insets.leading), alignment: .leading)
                .padding(.bottom, layout.insets.bottom + 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    /// 「更多」菜单：定时 / 网格线 / 水平仪收在一个菜单里，不再占一整行按钮。
    private var moreMenu: some View {
        Menu {
            Picker("定时拍摄", selection: $timerSeconds) {
                Text("关").tag(0)
                Text("3 秒").tag(3)
                Text("10 秒").tag(10)
            }
            .accessibilityIdentifier("camera.toolbar.timer")
            Toggle("网格线", isOn: $gridEnabled)
                .accessibilityIdentifier("camera.toolbar.grid")
            Toggle("水平仪", isOn: $levelEnabled)
                .accessibilityIdentifier("camera.toolbar.level")
        } label: {
            auxButtonLabel(
                icon: "slider.horizontal.3",
                active: timerSeconds > 0 || gridEnabled || levelEnabled,
                size: 36
            )
        }
        .accessibilityIdentifier("camera.toolbar.more")
    }

    private var recordingBar: some View {
        RecordingBar(
            seconds: camera.recordedSeconds,
            isPaused: camera.isRecordingPaused,
            onPauseToggle: {
                if camera.isRecordingPaused {
                    camera.resumeRecording()
                } else {
                    camera.pauseRecording()
                }
            }
        )
    }

    private var shutterRow: some View {
        HStack(spacing: 46) {
            modeCircle(symbol: "bolt.fill", label: "快拍", identifier: "camera.quick") {
                quickTapped()
            }
            .disabled(!canQuickOrRecord)
            shutterButton
            modeCircle(symbol: "record.circle", label: "录像", identifier: "camera.record") {
                toggleRecordButton()
            }
            .disabled(!canQuickOrRecord)
        }
        .frame(maxWidth: .infinity)
        .opacity(shutterRowOpacity)
    }

    /// 必填未填三键一起禁用 → 整体 38%；倒计时中禁用但不消失（75% 提示不可拍）。
    private var shutterRowOpacity: Double {
        if itemMissingRequired { return 0.38 }
        if isCountingDown { return 0.75 }
        return 1
    }

    /// 快门：**手指按下就拍**，不是松手才拍。
    ///
    /// 零快门延迟取的是「调用拍摄那一刻」的预览帧，所以越早调用越不容易把按动手势的
    /// 抖动拍进去（AVFoundation 头文件的建议）。松手前按满 0.3 秒则转为录像，按下时
    /// 拍的那张随之丢弃——长按录像不会多出一张照片。
    private var shutterButton: some View {
        ShutterButtonVisual(
            outerSize: isLandscape ? 66 : CSToken.shutterOuter,
            isRecording: camera.isRecording,
            isDisabled: itemMissingRequired || !isCameraReady,
            showBreathing: isCameraReady && !itemMissingRequired
                && !camera.isRecording && !isCountingDown
        )
        // 按下时轻微缩一下，给出「已经吃下这次按压」的手感（取代 Button 的按压缩放）。
        .scaleEffect(shutterPressing ? 0.9 : 1)
        .animation(.easeOut(duration: 0.1), value: shutterPressing)
        // 可点区域比视觉大一圈（系统相机的做法）：拇指按偏一点也算按到。
        .padding(6)
        .contentShape(Circle())
        .onLongPressGesture(
            minimumDuration: 0.3,
            maximumDistance: 24,
            perform: { shutterHoldRecognized() },
            onPressingChanged: { pressing in
                shutterPressing = pressing
                if pressing {
                    shutterPressed()
                } else {
                    shutterReleased()
                }
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("camera.shutter")
        .accessibilityLabel(camera.isRecording ? "停止录像" : "拍照")
        // 无障碍激活（Voice Control / UI 自动化的点按）没有「按下」过程，按短按处理。
        .accessibilityAction {
            shutterPressed()
            shutterReleased()
        }
    }

    private func zoomBadge(target: CGFloat) -> some View {
        let isCurrent = abs(camera.zoom - target) < 0.01
        return Button {
            camera.setZoom(target, animated: true)
        } label: {
            Text("\(String(format: "%g", target))×")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(isCurrent ? Color.black.opacity(0.78) : .white)
                .frame(width: CSToken.zoomBadgeDiameter, height: CSToken.zoomBadgeDiameter)
                .background {
                    if isCurrent {
                        Circle().fill(.white.opacity(0.9))
                    } else {
                        Circle().fill(.ultraThinMaterial)
                            .overlay(Circle().fill(Color.black.opacity(0.42)))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.pressScale)
        .disabled(!isCameraReady)
        .accessibilityIdentifier("camera.zoom.\(Int(target))")
    }

    private func modeCircle(
        symbol: String,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.system(size: 9))
            }
            .foregroundStyle(.white)
            .frame(width: CSToken.modeButtonDiameter, height: CSToken.modeButtonDiameter)
            .cameraGlass(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - 顶栏（需求 19）

    private var topBar: some View {
        HStack(spacing: 8) {
            recentThumbnail
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                toolbarButton(identifier: "camera.toolbar.flash", icon: flashIcon, enabled: isCameraReady) {
                    camera.cycleFlashMode()
                }
                toolbarButton(identifier: "camera.toolbar.lens", icon: "arrow.triangle.2.circlepath.camera", enabled: isCameraReady) {
                    camera.toggleLens()
                }
                toolbarButton(
                    identifier: "camera.toolbar.torch",
                    icon: camera.torchOn ? "bolt.fill" : "flashlight.off.fill",
                    tint: camera.torchOn ? CSToken.yellow : .white,
                    enabled: isCameraReady
                ) {
                    camera.setTorch(on: !camera.torchOn)
                }
                toolbarButton(identifier: "camera.toolbar.aspect", text: camera.aspect.title, enabled: isCameraReady) {
                    camera.setAspect(camera.aspect == .ratio4_3 ? .ratio16_9 : .ratio4_3)
                }
                moreMenu
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var flashIcon: String {
        switch camera.flashMode {
        case .off: "bolt.slash"
        case .auto: "bolt.badge.a"
        case .on: "bolt.fill"
        }
    }

    /// 最近一张的缩略图入口（进图库）。
    private var recentThumbnail: some View {
        // 读 tick：入库走流水线、env 无 @Published 变化，手动 bump 才能立即刷新
        _ = thumbnailTick
        return Button(action: onOpenLedger) {
            Group {
                if let capture = env.captures().first,
                   let photo = capture.photos.first,
                   let image = env.images.thumbnail(for: photo) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 15))
                        .foregroundStyle(CSToken.text2)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .cameraGlass(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.15), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("camera.openLedger")
    }

    private func toolbarButton(
        identifier: String,
        icon: String? = nil,
        text: String? = nil,
        tint: Color = .white,
        enabled: Bool = true,
        size: CGFloat = 40,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: size >= 40 ? 14 : 13, weight: .semibold))
                }
                if let text {
                    Text(text)
                        .font(.system(size: size >= 40 ? 11 : 10, weight: .bold))
                }
            }
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .cameraGlass(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.pressScale)
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }

    private func auxButtonLabel(icon: String, active: Bool, size: CGFloat = 40) -> some View {
        Image(systemName: icon)
            .font(.system(size: size >= 40 ? 14 : 13, weight: .semibold))
            .foregroundStyle(active ? CSToken.yellow : .white)
            .frame(width: size, height: size)
            .cameraGlass(Circle())
            .contentShape(Circle())
    }
    // MARK: - 栏目条（需求 18；批次 A 起按库内实体 sortOrder，enum 仅兜底）

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                    CSTagChip(
                        title: entry.name,
                        isSelected: entry.id == categoryId
                    ) {
                        categoryId = entry.id
                    }
                    .accessibilityIdentifier("camera.category.\(entry.id)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
    }
}
