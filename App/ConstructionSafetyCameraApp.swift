import SwiftData
import SwiftUI
import CSCore
import UIKit

/// 唯一职责：把「支持哪些界面方向」交给 `OrientationController`。
///
/// SwiftUI 的 `WindowGroup` 没有 UIAppDelegate 的方向回调入口，而系统方向锁下要强制横屏，
/// 必须让这里返回的掩码允许横屏——否则 `requestGeometryUpdate` 会被系统拒绝。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 后台自动增量备份（BGProcessingTask）：注册处理器并按当前配置安排首轮。
        AutoBackupScheduler.shared.register()
        AutoBackupScheduler.shared.refreshSchedule()
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationController.shared.mask
    }
}

@main
struct ConstructionSafetyCameraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var env = AppEnvironment.shared
    @StateObject private var lock: AppLock
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 冷启动即决定是否上锁；切前台不再重验（现场反复掏手机）。
        let faceIDEnabled = AppEnvironment.shared.profile().faceIdEnabled
        _lock = StateObject(wrappedValue: AppLock(enabled: faceIDEnabled))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(env)
                .environmentObject(lock)
                .modelContainer(env.container)
                // 主题跟随用户选择：跟随系统时传 nil（不干预系统外观）。
                .preferredColorScheme(env.themeMode.colorScheme)
                .tint(CSToken.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            // 回到后台时顺手清理：过期的回收站记录、残留的明文临时文件。
            if phase == .background {
                env.purgeExpiredTrash()
            }
            // 启动 / 前后台切换时刷新后台自动备份调度（充电 + 锁屏时静默增量）。
            if phase == .active || phase == .background {
                AutoBackupScheduler.shared.refreshSchedule()
            }
            // 前后台切换都重算一次逾期检查项：开关关着时函数自己会直接撤通知，零开销。
            if phase == .active { env.syncChecklistReminders() }
        }
    }
}

/// 主题偏好 → SwiftUI 色彩方案的映射。
///
/// CSCore 不依赖 SwiftUI，这一步翻译只能放在 App 层。
/// 跟随系统时返回 `nil`：`preferredColorScheme(nil)` 表示不干预，界面随系统外观走。
extension ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

private enum MainTab: Hashable {
    case camera, ledger, albums, search, settings

    /// `-uitest-tab=` 后面的标签名。
    init?(launchName: String) {
        switch launchName {
        case "camera": self = .camera
        case "ledger": self = .ledger
        case "albums": self = .albums
        case "search": self = .search
        case "settings": self = .settings
        default: return nil
        }
    }
}

/// 根视图：锁屏页 ↔ 五个主标签页，之上可叠一层开屏广告（provider 为 nil 时永不出现）。
struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var lock: AppLock
    @State private var tab: MainTab = LaunchFlags.initialTab.flatMap(MainTab.init(launchName:)) ?? .camera
    @State private var splashAd: SplashAd?

    var body: some View {
        ZStack {
            if lock.isLocked {
                LockScreenView()
                    .transition(.opacity)
                    .zIndex(9)
            } else if env.needsOnboarding {
                // 引导期间不挂主标签页：相机页不必在引导层下面白白启动摄像头会话。
                // 引导只在未看过（新装机）或设置页主动重放时出现，此时必然未上锁。
                CSToken.bg.ignoresSafeArea()
                    .transition(.opacity)
            } else {
                mainTabs
                    .transition(.opacity)
            }
            if env.needsOnboarding {
                // 分层：锁屏(9) > 引导(8) > 主标签页 > 开屏广告(10)。
                // 锁屏永远在最上——引导不含任何数据，等解锁后再看最不意外。
                OnboardingView {
                    env.finishOnboarding()
                }
                .transition(.opacity)
                .zIndex(8)
            }
            if let splashAd {
                SplashAdView(ad: splashAd) { self.splashAd = nil }
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: lock.isLocked)
        .animation(.easeInOut(duration: 0.25), value: env.needsOnboarding)
        .animation(.easeInOut(duration: 0.25), value: splashAd?.id)
        .task {
            // 校时失败静默保旧偏移；开屏广告无 provider 时直接返回 nil。
            await env.calibrateTime()
            splashAd = await SplashAdService.shared.currentAd()
            // 冷启动也要查一遍逾期检查项——不止前后台切换才算。
            await env.syncChecklistReminders()
        }
        .task {
            // 锁屏快拍扩展拍下的内容：冷启动遍历积压 + 常驻监听新增。
            await ExtensionCaptureImporter.shared.start()
            // 上次退出时没烧完的视频水印，启动继续烧（幂等：烧过的不重烧）。
            await env.resumePendingVideoBurns()
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchToSettingsTab)) { _ in
            tab = .settings
        }
    }

    private var mainTabs: some View {
        TabView(selection: $tab) {
            CameraScreen { tab = .ledger }
                .tint(CSToken.accent)
                .tabItem { Label("拍照", systemImage: "record.circle") }
                .tag(MainTab.camera)

            LedgerView()
                .tint(CSToken.accent)
                .tabItem { Label("图库", systemImage: "square.grid.3x3") }
                .tag(MainTab.ledger)

            AlbumsView()
                .tint(CSToken.accent)
                .tabItem { Label("相簿", systemImage: "rectangle.stack") }
                .tag(MainTab.albums)

            SearchView()
                .tint(CSToken.accent)
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(MainTab.search)

            SettingsView()
                .tint(CSToken.accent)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(MainTab.settings)
        }
        .tint(CSToken.orange)
        // 上面的橙色只给标签栏的选中态；页面内的系统控件统一用 accent 蓝，
        // 所以每个标签页的内容各自显式声明一次 tint。
        // 横竖屏只在相机页放开；其它页面一律竖屏。
        .onAppear {
            // 隐患详情「去相机补拍」的深链钩子：切到相机 tab。
            env.switchToCameraTab = { tab = .camera }
        }
        .task(id: tab) {
            let orientation = OrientationController.shared
            if tab == .camera {
                orientation.beginCameraMode()
            } else {
                orientation.endCameraMode()
            }
        }
    }
}
