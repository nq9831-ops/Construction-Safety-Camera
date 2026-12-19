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

    @EnvironmentObject var env: AppEnvironment
    /// 栏目条数据源：库内 Category 实体按 sortOrder（栏目可配置后不再读内置 enum，
    /// enum 仅在库空时兜底）。@Query 让设置页改名/增栏后栏目条自动刷新。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    var categoryRows: [CSCore.Category]
    @ObservedObject var orientation = OrientationController.shared
    @Environment(\.scenePhase) private var scenePhase
    @StateObject var camera = CameraSession()
    /// 真实的安全区（由背后那个遵守安全区的读取器回传）。
    @State var safeAreaInsets: EdgeInsets = EdgeInsets()

    // MARK: 拍摄上下文缓存

    @State var context = CaptureContextSnapshot()
    /// 预览水印的时间行来源：每秒走一次 `TimeSync.now()`，所见即所得才包括时间。
    @State var clockNow = TimeSync.now()

    // MARK: 拍摄意图

    @State var categoryId = CategoryDisplay.default.rawValue
    @State var itemName = ""
    @State var showProjectPicker = false
    /// 横屏的「拍摄信息」编辑面板。
    @State var showContextSheet = false

    // MARK: 辅助工具

    @AppStorage("camera.timerSeconds") var timerSeconds = 0
    @AppStorage("camera.gridEnabled") var gridEnabled = false
    @AppStorage("camera.levelEnabled") var levelEnabled = false

    // MARK: 快门状态

    @State var countdownRemaining: Int?
    @State var countdownTask: Task<Void, Never>?
    @State var isStoppingRecording = false
    /// 快门按下时发起的那张照片；按住转成录像后作废。
    @State var shutterPressCaptureId: UUID?
    @State var discardedPressCaptures: Set<UUID> = []
    @State var shutterHeldForRecording = false
    /// 按住转成了录像、但录像启动前就松了手：录像一开始就丢弃。
    @State var stopRecordingWhenStarted = false
    /// 快门是否正被按着（按压缩放用）。
    @State var shutterPressing = false
    /// 快门白闪的不透明度。
    @State var shutterFlashOpacity: Double = 0
    @State var isPinching = false
    @State var pinchBaseZoom: CGFloat = 1

    // MARK: 对焦框

    @State var focusPoint: CGPoint?
    @State var focusBoxOpacity: Double = 0
    @State var focusDismissTask: Task<Void, Never>?

    // MARK: 拍后确认与提示

    @State var pendingPhoto: PendingPhoto?
    @State var pendingVideo: PendingVideo?
    @State var showArchivedToast = false
    @State var toastTask: Task<Void, Never>?
    @State var alertMessage: String?
    /// 入库是走流水线的，env 没有 @Published 变化；手动 bump 让「最近一张」缩略图立即刷新。
    @State var thumbnailTick = 0

    var profile: UserProfile { env.profile() }
    var isLandscape: Bool { orientation.isLandscape }
    /// 成片宽高比（宽 ÷ 高），已按界面朝向换向。
    private var cameraPhotoAspect: CGFloat {
        let size = camera.photoPixelSize
        return size.height > 0 ? size.width / size.height : 4 / 3
    }
    var isCameraReady: Bool { camera.state == .running }
    var isCountingDown: Bool { countdownRemaining != nil }
    var itemMissingRequired: Bool {
        profile.itemNameRequired
            && itemName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// 快拍 / 录像键的可点条件；快门在倒计时要留着点（取消），单独判断。
    var canQuickOrRecord: Bool {
        isCameraReady && !itemMissingRequired && !isCountingDown && !camera.isRecording
    }
    var canStartRecording: Bool { canQuickOrRecord }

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

                if let pending = env.pendingHazardShoot {
                    hazardShootBanner(pending)
                }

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
                suggestionItems: itemSuggestionItems,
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
}
