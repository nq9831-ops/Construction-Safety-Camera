import SwiftUI
import SwiftData
import UIKit
import CSCore

/// 拍照页：取景、信息前置卡、水印实时预览（所见即所得）、快门三态与拍后确认。
///
/// 页面只做「编排」：
/// - 水印预览的行文本 / 字号 / 行高全部来自 CSCore 的同源公式
///   （`CaptureIngest.fields` → `resolvedLineTexts` → `WatermarkPreviewMetrics`），绝不自己拼行；
/// - 拍摄上下文（定位 / 地址 / 天气 / 瓦片）进页与每 30 秒刷新进缓存，
///   快门时刻直接从缓存冻结成 `CaptureDraft`，不等网络；
/// - 横竖屏由根视图通过 `OrientationController` 管理，本页只读它的状态。
struct CameraScreen: View {
    var onOpenLedger: () -> Void = {}

    @EnvironmentObject private var env: AppEnvironment
    /// 栏目条数据源：库内 Category 实体按 sortOrder（栏目可配置后不再读内置 enum，
    /// enum 仅在库空时兜底）。@Query 让设置页改名/增栏后栏目条自动刷新。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]
    @ObservedObject private var orientation = OrientationController.shared
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = CameraSession()
    /// 真实的安全区（由背后那个遵守安全区的读取器回传）。
    @State private var safeAreaInsets: EdgeInsets = EdgeInsets()

    // MARK: 拍摄上下文缓存

    @State private var context = CaptureContextSnapshot()
    /// 预览水印的时间行来源：每秒走一次 `TimeSync.now()`，所见即所得才包括时间。
    @State private var clockNow = TimeSync.now()

    // MARK: 拍摄意图

    @State private var categoryId = CategoryDisplay.default.rawValue
    @State private var itemName = ""
    @State private var showProjectPicker = false
    /// 横屏的「拍摄信息」编辑面板。
    @State private var showContextSheet = false

    // MARK: 辅助工具

    @AppStorage("camera.timerSeconds") private var timerSeconds = 0
    @AppStorage("camera.gridEnabled") private var gridEnabled = false
    @AppStorage("camera.levelEnabled") private var levelEnabled = false

    // MARK: 快门状态

    @State private var countdownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var isStoppingRecording = false
    /// 快门按下时发起的那张照片；按住转成录像后作废。
    @State private var shutterPressCaptureId: UUID?
    @State private var discardedPressCaptures: Set<UUID> = []
    @State private var shutterHeldForRecording = false
    /// 按住转成了录像、但录像启动前就松了手：录像一开始就丢弃。
    @State private var stopRecordingWhenStarted = false
    /// 快门是否正被按着（按压缩放用）。
    @State private var shutterPressing = false
    /// 快门白闪的不透明度。
    @State private var shutterFlashOpacity: Double = 0
    @State private var isPinching = false
    @State private var pinchBaseZoom: CGFloat = 1

    // MARK: 对焦框

    @State private var focusPoint: CGPoint?
    @State private var focusBoxOpacity: Double = 0
    @State private var focusDismissTask: Task<Void, Never>?

    // MARK: 拍后确认与提示

    @State private var pendingPhoto: PendingPhoto?
    @State private var pendingVideo: PendingVideo?
    @State private var showArchivedToast = false
    @State private var toastTask: Task<Void, Never>?
    @State private var alertMessage: String?
    /// 入库是走流水线的，env 没有 @Published 变化；手动 bump 让「最近一张」缩略图立即刷新。
    @State private var thumbnailTick = 0

    private var profile: UserProfile { env.profile() }
    private var isLandscape: Bool { orientation.isLandscape }
    /// 成片宽高比（宽 ÷ 高），已按界面朝向换向。
    private var cameraPhotoAspect: CGFloat {
        let size = camera.photoPixelSize
        return size.height > 0 ? size.width / size.height : 4 / 3
    }
    private var isCameraReady: Bool { camera.state == .running }
    private var isCountingDown: Bool { countdownRemaining != nil }
    private var itemMissingRequired: Bool {
        profile.itemNameRequired
            && itemName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// 快拍 / 录像键的可点条件；快门在倒计时要留着点（取消），单独判断。
    private var canQuickOrRecord: Bool {
        isCameraReady && !itemMissingRequired && !isCountingDown && !camera.isRecording
    }
    private var canStartRecording: Bool { canQuickOrRecord }

    // MARK: - 视图

    var body: some View {
        GeometryReader { proxy in
            // 取景框几何全页共用一份：预览、水印预览、控件都按同一个成片画幅来摆。
            let layout = CameraFrameLayout(
                size: proxy.size,
                insets: safeAreaInsets,
                isLandscape: isLandscape,
                photoAspect: cameraPhotoAspect
            )
            ZStack {
                Color.black

                // 取景器只占「成片画幅」这一块：按成片比例完整显示，控件全部落在它之外的黑边里。
                CameraPreview(
                    camera: camera,
                    onTap: { layerPoint, devicePoint in
                        // 预览视图不再铺满全屏：它的坐标要加上自身原点才是屏幕坐标（对焦框用）。
                        let screenPoint = CGPoint(
                            x: layerPoint.x + layout.frameRect.minX,
                            y: layerPoint.y + layout.frameRect.minY
                        )
                        handleFocusTap(layerPoint: screenPoint, devicePoint: devicePoint)
                    },
                    onCaptureAngleChange: { angle in
                        // 预览层报回的拍摄角度要写进照片 / 视频输出连接，成片才是「拿正」的
                        camera.applyCaptureAngle(angle)
                    }
                )
                .frame(width: layout.frameRect.width, height: layout.frameRect.height)
                .position(x: layout.frameRect.midX, y: layout.frameRect.midY)
                .gesture(zoomPinchGesture)

                stateOverlay(photoRect: layout.photoRect)

                // 无摄像头（模拟器）也要给水印预览与角标：布局和无障碍标识可验证
                if isCameraReady || camera.state == .unavailable {
                    finderOverlays(photoRect: layout.photoRect)
                }

                // 快门白闪：只盖住成片画面
                Color.white
                    .opacity(shutterFlashOpacity)
                    .frame(width: layout.photoRect.width, height: layout.photoRect.height)
                .position(x: layout.photoRect.midX, y: layout.photoRect.midY)
                .allowsHitTesting(false)

                controlLayer(layout)
                countdownOverlay
                toastOverlay
            }
        }
        .ignoresSafeArea()
        // 安全区读数：上面那层几何读取忽略了安全区，自己报出的安全区恒为 0。
        // 这里放一个**遵守**安全区的读取器，把真实数值回传给布局。
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.safeAreaInsets, initial: true) { _, insets in
                        safeAreaInsets = insets
                    }
            }
        }
        // 拍照页是全屏沉浸界面，隐藏标签栏
        .toolbar(.hidden, for: .tabBar)
        // 白底片上的黑场 + 白字是相机页的固定设计：钉住深色，让本页引用的动态
        // 令牌（text2 等）与毛玻璃在浅色 App 主题下也解析到深色值。
        .preferredColorScheme(.dark)
        .onAppear { LocationProvider.shared.start() }
        // 测试宿主（AppTests 的宿主进程）里不启动相机：没有用户在场，权限请求
        // 与空会话的 startRunning 会拖住整个进程的媒体管线——实测会让同进程里
        // AVAssetWriter 的就绪信号迟迟不来（视频水印合成器的单测因此超时）。
        .task {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                await camera.start()
            }
        }
        .task { await contextLoop() }
        // 每秒走动的水印时间同样会让自动化等不到「静止」，测试运行时不启动。
        .task { if !LaunchFlags.isUITest { await clockLoop() } }
        .onDisappear { handleLeave() }
        .sheet(isPresented: $showProjectPicker) { ProjectSitePicker() }
        // 横屏的拍摄信息改为按需弹出（竖屏常驻在信息卡里）。
        .sheet(isPresented: $showContextSheet) {
            CameraContextSheet(
                itemName: $itemName,
                categoryId: $categoryId,
                showProjectPicker: $showProjectPicker,
                suggestionNames: itemSuggestionNames,
                canSaveCommon: canSaveItemAsCommon,
                onSaveCommon: saveItemAsCommon
            )
            .environmentObject(env)
            // 与拍照页同一套深色取景配色
            .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            // 冷启动时界面还没激活，旋转请求会被系统忽略；激活后按当前握持方向再请求一次。
            if phase == .active { orientation.refreshGeometry() }
        }
        .fullScreenCover(item: $pendingPhoto) { pending in
            PhotoConfirmView(pending: pending, onFinish: {
                pendingPhoto = nil
                thumbnailTick += 1
            })
            .interactiveDismissDisabled()
        }
        .fullScreenCover(item: $pendingVideo) { pending in
            VideoConfirmView(pending: pending, onFinish: {
                pendingVideo = nil
                thumbnailTick += 1
            })
            .interactiveDismissDisabled()
        }
        .alert("拍摄提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - 相机状态占位（需求 1）

    @ViewBuilder private func stateOverlay(photoRect: CGRect) -> some View {
        switch camera.state {
        case .idle, .configuring:
            ProgressView().controlSize(.large).tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            // 模拟器 / 无摄像头设备：占位不崩溃，页面其余部分照常。提示落在成片画幅的正中。
            VStack(spacing: 10) {
                Image(systemName: "video.slash")
                    .font(.system(size: 40))
                    .foregroundStyle(CSToken.text2)
                Text("无可用摄像头")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: photoRect.width, height: photoRect.height)
            .position(x: photoRect.midX, y: photoRect.midY)
        case .failed(let reason):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36))
                    .foregroundStyle(CSToken.amber)
                Text(reason)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("去设置")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .frame(minHeight: 44)
                        .background(CSToken.orange, in: Capsule())
                }
                .buttonStyle(.pressScale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .running:
            EmptyView()
        }
    }

    // MARK: - 取景叠层（网格 / 水平仪 / 角标 / 水印预览 / 对焦框）

    /// 全部叠层都画在成片画幅（`photoRect`）之内：网格、水平仪、角标、水印预览
    /// 的边界就是成片的边界。
    private func finderOverlays(photoRect: CGRect) -> some View {
        ZStack {
            if gridEnabled {
                GridOverlay()
                    .frame(width: photoRect.width, height: photoRect.height)
                    .position(x: photoRect.midX, y: photoRect.midY)
            }
            if levelEnabled {
                LevelIndicator(rollDegrees: orientation.rollDegrees)
                    .frame(width: photoRect.width, height: photoRect.height)
                    .position(x: photoRect.midX, y: photoRect.midY)
            }
            ViewfinderCorners()
                .frame(width: photoRect.width, height: photoRect.height)
                .position(x: photoRect.midX, y: photoRect.midY)
            watermarkPreview(photoRect: photoRect)
            if let focusPoint {
                FocusBoxView(point: focusPoint)
                    .opacity(focusBoxOpacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    /// 水印实时预览：画在成片画幅里，与成图渲染器逐项同源。
    ///
    /// 字号、行高、内边距来自 `WatermarkPreviewMetrics(layout:imageSize:displaySize:)`
    /// ——与入库时的 `scaledForImageWidth` 同一次放大、再按显示比例缩小；
    /// 行数截断、文字内缩、底衬宽度、贴边方向与二维码 / 小地图的位置也都是渲染器的公式。
    /// 取景器按成片比例完整显示，所以预览贴着画幅边缘 = 成片贴着照片边缘。
    private func watermarkPreview(photoRect: CGRect) -> some View {
        let draft = previewDraft
        let layout = CaptureIngest.layout(for: profile, statusTitle: draft.statusTitle)
        let fields = env.ingest.fields(for: draft, fieldOrder: layout.fieldOrder)
        let imageSize = camera.photoPixelSize
        let metrics = WatermarkPreviewMetrics(layout: layout, imageSize: imageSize, displaySize: photoRect.size)
        let lines = Array(
            layout.resolvedLineTexts(for: fields)
                .prefix(metrics.maxVisibleLines(canvasHeight: photoRect.height, hasStatusLine: true))
        )

        // 二维码与定位小地图：落点公式与渲染器同源。画布坐标原点在左下，这里换到左上。
        let inset = layout.scaledForImageWidth(imageSize.width)
            .resolvedHorizontalInset(forWidth: imageSize.width)
        let ratio = imageSize.width > 0 ? photoRect.width / imageSize.width : 0
        func toDisplay(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.minX * ratio,
                y: (imageSize.height - rect.maxY) * ratio,
                width: rect.width * ratio,
                height: rect.height * ratio
            )
        }
        let qrFrame = QRCodeRenderer.frame(
            inCanvasOf: imageSize, watermarkPosition: layout.position, inset: inset
        )
        // 小地图：没有瓦片（定位不可用 / 未开启）时成片里不画，预览同样不画。
        let mapFrame = previewDraft.mapTile == nil ? nil : QRCodeRenderer.miniMapFrame(
            inCanvasOf: imageSize, watermarkPosition: layout.position, inset: inset
        )
        return WatermarkPreviewOverlay(
            statusTitle: layout.resolvedStatusTitle ?? draft.statusTitle,
            lines: lines,
            metrics: metrics,
            textColorHex: layout.resolvedTextColorHex,
            qrFrame: toDisplay(qrFrame),
            mapFrame: mapFrame.map(toDisplay)
        )
        .frame(width: photoRect.width, height: photoRect.height)
        .position(x: photoRect.midX, y: photoRect.midY)
    }

    // MARK: - 控制层

    /// 控件层。竖屏与横屏共用最外层读到的取景框几何与安全区——
    /// 本页根布局已经忽略安全区，嵌套的几何读取拿到的安全区会是 0，不能再用。
    @ViewBuilder private func controlLayer(_ layout: CameraFrameLayout) -> some View {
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

    // MARK: - 拍摄信息（需求 3–6）
    //
    // 检查项、栏目、工程、地点统一收进「拍摄信息」胶囊与它的编辑面板
    // （`CameraContextPill` / `CameraContextSheet`），画面上方不再常驻大卡片。

    /// 当前栏目的常用检查项名称（内置在前、自定义在后），编辑面板最多展示 10 个。
    /// 读 `checklistRevision`：增删词条靠 bump 计数驱动这一行立即重算。
    private var itemSuggestionNames: [String] {
        _ = env.checklistRevision
        return env.checklistItems(categoryId: categoryId).map(\.name)
    }

    /// 已输入的检查项不在本栏目词库里 → 可以「存为常用」。
    private var canSaveItemAsCommon: Bool {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !itemSuggestionNames.contains(trimmed)
    }

    private func saveItemAsCommon() {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard env.addCustomChecklistItem(name: trimmed, categoryId: categoryId) else { return }
        triggerHaptic()
    }

    private var itemDisplayValue: String {
        let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        // 未填态是「先拍后补」的灰字占位，不是错误；只有必填开关打开才是错误态
        return itemMissingRequired ? "点击填写后才能拍摄" : "现场填写或拍后补录"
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

    // MARK: - 倒计时与轻提示

    @ViewBuilder private var countdownOverlay: some View {
        if let remaining = countdownRemaining {
            Text("\(remaining)")
                .font(.system(size: CSToken.countdownSize, weight: .bold))
                .foregroundStyle(Color(hex: 0xFFE9D6))
                .shadow(color: CSToken.orange.opacity(0.9), radius: 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var toastOverlay: some View {
        if showArchivedToast {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(CSToken.success)
                Text("已归档")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .cameraGlass(Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 手势

    /// 捏合变焦：手势开始记下基准，过程中「基准 × magnification」，不累计
    /// （MagnifyGesture 的 magnification 每次手势都从 1 开始）。
    private var zoomPinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard isCameraReady else { return }
                if !isPinching {
                    isPinching = true
                    pinchBaseZoom = camera.zoom
                }
                camera.setZoom(pinchBaseZoom * value.magnification)
            }
            .onEnded { _ in isPinching = false }
    }

    // MARK: - 动作

    /// 手指按下快门：立刻发起拍摄（零快门延迟取的是此刻的预览帧），并给出快门反馈。
    private func shutterPressed() {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording, !isCountingDown else { return }
        // 定时拍摄在松手时才启动倒计时，不在按下时偷拍一张。
        guard timerSeconds <= 0 else { return }
        triggerHaptic()
        flashShutter()
        let token = UUID()
        shutterPressCaptureId = token
        capturePhoto(quick: profile.quickCaptureEnabled, pressToken: token)
    }

    /// 按住满 0.3 秒：转为录像，按下时拍的那张作废——长按录像不会多出一张照片。
    private func shutterHoldRecognized() {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording, !isCountingDown else { return }
        if let token = shutterPressCaptureId {
            discardedPressCaptures.insert(token)
            shutterPressCaptureId = nil
        }
        // 那张作废了，按下时的白闪也一并收掉。
        shutterFlashOpacity = 0
        shutterHeldForRecording = true
        triggerHaptic()
        startRecording()
    }

    /// 手指松开：录像中 → 停止并进确认页；倒计时中 → 取消；设了定时 → 启动倒计时。
    /// 普通短按什么都不用做——照片在按下时已经拍了。
    private func shutterReleased() {
        defer { shutterHeldForRecording = false }
        if camera.isRecording {
            stopRecordingToConfirm()
            return
        }
        // 按住转成了录像、但录像还没真正开始就松了手：记下来，等它一开始就丢弃，
        // 不留一段没人管的录像（见 `startRecording`）。
        if shutterHeldForRecording {
            stopRecordingWhenStarted = true
            return
        }
        if isCountingDown {
            cancelCountdown()
            return
        }
        guard isCameraReady, !itemMissingRequired, timerSeconds > 0 else { return }
        triggerHaptic()
        startCountdown()
    }

    /// 快门白闪：按下瞬间的视觉反馈，与系统相机一致。
    private func flashShutter() {
        guard !LaunchFlags.isUITest else { return }
        shutterFlashOpacity = 0.55
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.22)) { shutterFlashOpacity = 0 }
        }
    }

    private func quickTapped() {
        guard canQuickOrRecord else { return }
        triggerHaptic()
        capturePhoto(quick: true)
    }

    private func toggleRecordButton() {
        guard canQuickOrRecord else { return }
        if camera.isRecording {
            stopRecordingToConfirm()
        } else {
            triggerHaptic()
            startRecording()
        }
    }

    /// 拍照并按模式分流。`pressToken` 非空表示这张是「快门按下」时发起的：
    /// 按下后如果转成了录像，这张作废（见 `shutterHoldRecognized`）。
    private func capturePhoto(quick: Bool, pressToken: UUID? = nil) {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording else { return }
        // 确认页模式一次只收一张：确认页弹出前连按两下，第二张会顶掉第一张的确认。
        // 快拍模式允许连拍——相机层最多 3 张同时在途，处理不过来的由它回 busy。
        if !quick, camera.isCapturingPhoto { return }
        if pressToken == nil { triggerHaptic() }
        // 快门时刻冻结上下文。必须在发起拍摄**之前**取：零快门延迟的照片时间戳早于
        // 系统回调返回的时刻，等拿到字节再取，记下的时间会晚于真实曝光。
        let draft = makeDraft(capturedAt: TimeSync.now(), isArchived: true)
        Task {
            do {
                let data = try await camera.capturePhoto()
                if let pressToken, discardedPressCaptures.remove(pressToken) != nil { return }
                if pressToken != nil { shutterPressCaptureId = nil }
                if quick {
                    try await quickArchive(data, draft: draft)
                    thumbnailTick += 1
                } else {
                    pendingPhoto = PendingPhoto(data: data, draft: draft)
                }
            } catch CameraSessionError.busy {
                // 连拍快过了处理速度（在途已满），这一下没拍上。弹窗会打断拍摄，
                // 改用一下较重的震动如实提示。
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    /// 快拍：直接入库归档，不进确认页；失败弹 alert。
    /// 入库走后台流水线——哈希、加密、水印渲染都不占主线程，拍完界面照常响应。
    private func quickArchive(_ data: Data, draft: CaptureDraft) async throws {
        let layout = CaptureIngest.layout(for: profile, statusTitle: draft.statusTitle)
        _ = try await env.ingest.ingestPhotoInBackground(data, draft: draft, layout: layout, in: env.context)
        env.save()
        showArchivedToastForAWhile()
    }

    private func startRecording() {
        guard canStartRecording else { return }
        Task {
            do {
                // 录像参数跟随用户设置：4K 与静音
                try await camera.startRecording(fourK: profile.video4KEnabled, muted: profile.micMuted)
                if stopRecordingWhenStarted {
                    // 手指比录像启动先松开：这段录像不到零点几秒，没有取证价值，
                    // 直接丢弃，不进确认页、也不报「录像太短」。
                    stopRecordingWhenStarted = false
                    camera.cancelRecording()
                }
            } catch {
                stopRecordingWhenStarted = false
                alertMessage = error.localizedDescription
            }
        }
    }

    private func stopRecordingToConfirm() {
        guard !isStoppingRecording, camera.isRecording else { return }
        isStoppingRecording = true
        Task {
            do {
                let video = try await camera.stopRecording()
                pendingVideo = PendingVideo(
                    url: video.url,
                    duration: video.duration,
                    draft: makeDraft(capturedAt: TimeSync.now(), isArchived: true)
                )
            } catch {
                alertMessage = error.localizedDescription
            }
            isStoppingRecording = false
        }
    }

    private func startCountdown() {
        guard timerSeconds > 0 else { return }
        countdownRemaining = timerSeconds
        countdownTask?.cancel()
        countdownTask = Task {
            while !Task.isCancelled, let current = countdownRemaining, current > 1 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                countdownRemaining = (countdownRemaining ?? 1) - 1
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            countdownRemaining = nil
            triggerHaptic()
            capturePhoto(quick: profile.quickCaptureEnabled)
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    private func showArchivedToastForAWhile() {
        showArchivedToast = true
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            showArchivedToast = false
        }
    }

    private func triggerHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - 对焦（需求 21）

    private func handleFocusTap(layerPoint: CGPoint, devicePoint: CGPoint) {
        guard isCameraReady else { return }
        camera.focusAndExpose(atDevicePoint: devicePoint)
        focusDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            focusPoint = layerPoint
            focusBoxOpacity = 1
        }
        focusDismissTask = Task { await dismissFocusWhenSettled() }
    }

    /// `isAdjustingFocus` 归 false 后停留 1.2 秒淡出，并恢复连续自动对焦。
    private func dismissFocusWhenSettled() async {
        while camera.isAdjustingFocus, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.35)) {
            focusBoxOpacity = 0
        }
        camera.resetFocusIfFocused()
    }

    // MARK: - 草稿（需求 24）

    /// 快门时刻冻结的拍摄上下文。坐标 / 地址 / 天气 / 瓦片全部来自缓存，不等网络。
    private func makeDraft(capturedAt: Date, isArchived: Bool) -> CaptureDraft {
        let project = env.currentProject
        let site = env.currentSite
        return CaptureDraft(
            categoryId: categoryId,
            itemName: itemName.trimmingCharacters(in: .whitespacesAndNewlines),
            projectId: project?.id,
            siteId: site?.id,
            projectName: project?.name ?? "",
            siteName: site?.name ?? "",
            capturedAt: capturedAt,
            lat: context.lat,
            lng: context.lng,
            address: context.address,
            altitude: context.altitude,
            heading: context.heading,
            weatherText: context.weatherText,
            locationAccuracy: context.accuracy,
            mapTile: context.mapTile,
            inspectorName: profile.inspectorName,
            isArchived: isArchived
        )
    }

    /// 预览水印用的「活」草稿：时间行每秒走一次可信时间，其余与真实快门同一组装函数。
    private var previewDraft: CaptureDraft {
        makeDraft(capturedAt: clockNow, isArchived: true)
    }

    // MARK: - 生命周期与上下文缓存（需求 23 / 28）

    private func handleLeave() {
        LocationProvider.shared.stop()
        // 未保存的录像直接丢弃，明文临时文件由系统清理任务兜底
        camera.cancelRecording()
        camera.stop()
        countdownTask?.cancel()
        countdownRemaining = nil
        focusDismissTask?.cancel()
        toastTask?.cancel()
        shutterPressCaptureId = nil
        discardedPressCaptures.removeAll()
        shutterHeldForRecording = false
        stopRecordingWhenStarted = false
        shutterPressing = false
    }

    /// 进页立即刷新一次，之后每 30 秒一轮。
    private func contextLoop() async {
        await refreshContext()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            await refreshContext()
        }
    }

    private func refreshContext() async {
        if let fix = await LocationProvider.shared.current(timeout: 5) {
            context.lat = fix.lat
            context.lng = fix.lng
            context.altitude = fix.altitude
            context.heading = fix.heading
            context.accuracy = fix.horizontalAccuracy
        }
        // 定位不可信时不刷新地址 / 天气 / 瓦片，保留上一轮缓存；水印层会如实降级
        guard context.hasLocation else { return }
        if let address = await GeocodeService.shared.address(lat: context.lat, lng: context.lng) {
            context.address = address
        }
        // 天气 / 瓦片只在用户打开对应开关时取——没开的字段烧进水印反而奇怪
        if profile.weatherEnabled,
           let weather = await WeatherService.shared.weatherText(lat: context.lat, lng: context.lng) {
            context.weatherText = weather
        }
        if profile.mapTileEnabled,
           let tile = await MapTileService.shared.tileData(lat: context.lat, lng: context.lng) {
            context.mapTile = tile
        }
    }

    private func clockLoop() async {
        while !Task.isCancelled {
            clockNow = TimeSync.now()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
