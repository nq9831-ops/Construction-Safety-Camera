import XCTest
@testable import CSCore

/// 相机控制的纯逻辑测试。
///
/// 闪光灯与镜头切换的**决策**放在 `CSCore`（不依赖 AVFoundation），
/// 因为它们是顺序与状态机，能在 macOS 上秒级验证；映射到
/// `AVCaptureDevice` 只是执行。真机之前先把「按一下变成什么」钉死。
final class CameraControlTests: XCTestCase {

    // MARK: - 闪光灯

    /// 三档循环：关 → 自动 → 开 → 关。写错一个分支，用户按三下会发现回不去。
    func testFlashCyclesOffAutoOn() {
        XCTAssertEqual(CameraFlashMode.off.next, .auto)
        XCTAssertEqual(CameraFlashMode.auto.next, .on)
        XCTAssertEqual(CameraFlashMode.on.next, .off, "第三下必须回到关，否则永远关不掉")
    }

    /// 连续点按一整圈应回到起点。
    func testFlashCycleReturnsToStart() {
        var mode = CameraFlashMode.off
        for _ in 0..<3 { mode = mode.next }
        XCTAssertEqual(mode, .off)
    }

    func testFlashHasExactlyThreeModes() {
        XCTAssertEqual(CameraFlashMode.allCases, [.off, .auto, .on])
    }

    // MARK: - 镜头

    func testLensTogglesBothWays() {
        XCTAssertEqual(CameraLens.back.toggled, .front)
        XCTAssertEqual(CameraLens.front.toggled, .back, "来回切换必须对称")
    }

    func testLensToggleIsItsOwnInverse() {
        for lens in CameraLens.allCases {
            XCTAssertEqual(lens.toggled.toggled, lens)
        }
    }

    /// 前置镜头没有闪光灯：UI 与执行层都据此禁用闪光灯，避免出现可点但无效的按钮。
    func testFrontLensSupportsNoFlash() {
        XCTAssertFalse(CameraLens.front.supportsFlash)
        XCTAssertTrue(CameraLens.back.supportsFlash)
    }

    // MARK: - 变焦

    /// 变焦夹取：低于 1× 会露出画面外，高于 8× 在手机上已是数字裁切噪点。
    func testZoomIsClampedToUsableRange() {
        XCTAssertEqual(CameraZoom.clamp(0.5), CameraZoom.minimum)
        XCTAssertEqual(CameraZoom.clamp(1.0), 1.0)
        XCTAssertEqual(CameraZoom.clamp(3.4), 3.4)
        XCTAssertEqual(CameraZoom.clamp(20), CameraZoom.maximum)
    }

    func testZoomBoundsAreSane() {
        XCTAssertEqual(CameraZoom.minimum, 1.0, "低于 1× 会露出镜头边缘之外的画面")
        XCTAssertGreaterThan(CameraZoom.maximum, CameraZoom.minimum)
    }
}
