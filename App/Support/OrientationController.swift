import CoreMotion
import UIKit

/// 相机页的横竖屏控制。
///
/// 两件事：
/// 1. **系统方向锁开着也要能横拍**。iOS 的旋转锁只拦「自动旋转」，不拦
///    `UIWindowScene.requestGeometryUpdate`。所以相机页用加速度计判断物理朝向，
///    主动请求横屏；前提是 `AppDelegate.application(_:supportedInterfaceOrientationsFor:)`
///    返回的掩码允许横屏——掩码就存在这里的 `mask` 里，进相机页放开、离开收回到竖屏。
/// 2. **水平仪**。同一个传感器顺带给出机身倾斜角，取景器叠一条倾角线。
///
/// 倾角算法：`roll = atan2(gravity.y, gravity.x)`（度）。竖持时重力是 (0, −1)，
/// roll = −90°；横持时重力是 (±1, 0)，roll = 0° 或 180°。
@MainActor
final class OrientationController: ObservableObject {
    static let shared = OrientationController()

    /// `AppDelegate` 回读的支持方向掩码。
    private(set) var mask: UIInterfaceOrientationMask = .portrait

    /// 当前是否物理横持。
    @Published private(set) var isLandscape = false

    /// 机身相对水平线的倾斜角（度，顺时针为正）；手机放平时保持上一次读数。
    @Published private(set) var rollDegrees: CGFloat = 0

    private let motion = CMMotionManager()
    private var pendingLandscape: Bool?
    private var pendingCount = 0

    /// UI 测试钩子：真机 XCUITest 无法旋转手机，用启动参数 `-uitest-landscape` 强制按横持处理。
    private let forcedLandscape = CommandLine.arguments.contains("-uitest-landscape")

    private init() {}

    /// 进入相机页：放开横屏、开始监听、按当前握持方向请求界面方向。
    func beginCameraMode() {
        mask = .allButUpsideDown
        startMotion()
        if forcedLandscape {
            isLandscape = true
            requestGeometry(.landscape)
            return
        }
        requestGeometry(isLandscape ? .landscape : .portrait)
    }

    /// 离开相机页：停止监听，掩码收回竖屏，界面转回竖屏。
    func endCameraMode() {
        stopMotion()
        mask = .portrait
        isLandscape = false
        rollDegrees = 0
        requestGeometry(.portrait)
    }

    // MARK: - 传感器

    private func startMotion() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 15.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let gravity = motion?.gravity else { return }
            self?.consume(gravityX: gravity.x, gravityY: gravity.y, gravityZ: gravity.z)
        }
    }

    private func stopMotion() {
        guard motion.isDeviceMotionActive else { return }
        motion.stopDeviceMotionUpdates()
        pendingLandscape = nil
        pendingCount = 0
    }

    private func consume(gravityX: Double, gravityY: Double, gravityZ: Double) {
        // UI 测试强制横屏时忽略真实传感器读数。
        guard !forcedLandscape else { return }
        // 手机平放（z 分量占主导）时横竖没有意义，保持上一次的判断。
        guard abs(gravityZ) < 0.75 else { return }

        let roll = CGFloat(atan2(gravityY, gravityX) * 180 / .pi)
        let isPortrait = abs(roll) > 45 && abs(roll) < 135

        // 倾斜角：相对「当前握持方式下的水平线」。
        let reference: CGFloat
        if isPortrait {
            reference = roll < 0 ? -90 : 90
        } else {
            reference = roll < -90 || roll > 90 ? 180 : 0
        }
        let tilt = normalize(reference - roll)
        if abs(tilt) <= 45 {
            rollDegrees = tilt
        }

        // 连续两次读数一致才切换，避免在 45° 附近抖动来回转屏。
        if pendingLandscape == !isPortrait {
            pendingCount += 1
        } else {
            pendingLandscape = !isPortrait
            pendingCount = 1
        }
        guard pendingCount >= 2, !isPortrait != isLandscape else { return }
        isLandscape = !isPortrait
        requestGeometry(isLandscape ? .landscape : .portrait)
    }

    private func normalize(_ degrees: CGFloat) -> CGFloat {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value
    }

    // MARK: - 界面方向

    /// 按当前握持方式重新请求界面方向。
    ///
    /// 用在界面**刚刚激活**的时候：冷启动进相机页时窗口还没激活，旋转请求会被系统
    /// 忽略；真机靠加速度计的后续读数会再请求，强制横屏的测试开关没有后续读数，
    /// 不补这一次就会停在竖屏。
    func refreshGeometry() {
        requestGeometry(isLandscape ? .landscape : .portrait)
    }

    /// 请求界面转到指定方向。只在当前界面方向不符时才发请求，避免无谓的重排。
    ///
    /// 先让根控制器重新询问「支持哪些方向」：支持方向由 `AppDelegate` 动态给出，
    /// 系统不会自己重新询问——不改这一步，手机没有转动时系统仍按旧的方向掩码判断，
    /// 请求会被拒绝。
    func requestGeometry(_ orientations: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let current = scene.interfaceOrientation
        let alreadyMatches: Bool
        switch current {
        case .landscapeLeft, .landscapeRight:
            alreadyMatches = orientations == .landscape
        case .portrait, .portraitUpsideDown:
            alreadyMatches = orientations == .portrait
        default:
            alreadyMatches = false
        }
        guard !alreadyMatches else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { _ in }
    }
}
