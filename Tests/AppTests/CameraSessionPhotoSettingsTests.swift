import XCTest
import AVFoundation
@testable import ConstructionSafetyCamera

/// CameraSession 拍照设置的纯函数与在途闸门：不依赖摄像头，模拟器可跑。
/// 真实对焦与成像质量只能真机验证，这里的用例守住的是可单测的契约。
final class CameraSessionPhotoSettingsTests: XCTestCase {

    // MARK: - 画质优先级

    /// 每张照片的画质优先级跟随输出上限：会话配置里上限已拉到 .quality，
    /// 单张设置直接取上限值（不得超过——头文件校验规则），取证照片不被降级。
    func testPhotoSettingsFollowsMaxQualityPrioritization() {
        for max: AVCapturePhotoOutput.QualityPrioritization in [.quality, .balanced, .speed] {
            let settings = CameraSession.makePhotoSettings(
                availableCodecTypes: [.jpeg],
                supportedFlashModes: [.off],
                wantedFlashMode: nil,
                maxPhotoQualityPrioritization: max
            )
            XCTAssertEqual(settings.photoQualityPrioritization, max)
        }
    }

    /// 闪光档位只在输出支持列表内写入；不支持的档位与「无闪光灯镜头」都保持默认关闭
    /// （写入不支持的档位会抛 NSInvalidArgumentException）。
    func testPhotoSettingsOnlyWritesSupportedFlashMode() {
        let supported = CameraSession.makePhotoSettings(
            availableCodecTypes: [.jpeg],
            supportedFlashModes: [.off, .auto, .on],
            wantedFlashMode: .on,
            maxPhotoQualityPrioritization: .quality
        )
        XCTAssertEqual(supported.flashMode, .on)

        let unsupported = CameraSession.makePhotoSettings(
            availableCodecTypes: [.jpeg],
            supportedFlashModes: [.off],
            wantedFlashMode: .on,
            maxPhotoQualityPrioritization: .quality
        )
        XCTAssertEqual(unsupported.flashMode, .off, "不支持 .on 时不写入，保持默认关闭")

        let noFlashLens = CameraSession.makePhotoSettings(
            availableCodecTypes: [.jpeg],
            supportedFlashModes: [.off],
            wantedFlashMode: nil,
            maxPhotoQualityPrioritization: .quality
        )
        XCTAssertEqual(noFlashLens.flashMode, .off, "前置镜头没有闪光灯：不传档位")
    }

    /// 没有 JPEG 编码器时退到默认设置（默认即 JPEG 格式 + balanced），构造不抛异常。
    func testPhotoSettingsFallsBackToDefaultFormatWithoutJPEG() {
        let settings = CameraSession.makePhotoSettings(
            availableCodecTypes: [],
            supportedFlashModes: [],
            wantedFlashMode: nil,
            maxPhotoQualityPrioritization: .balanced
        )
        XCTAssertEqual(settings.photoQualityPrioritization, .balanced)
    }

    // MARK: - 在途闸门

    /// 头文件允许并发在途（"Clients need not wait for a capture photo request to
    /// complete before issuing another request."）：3 张并发放行，第 4 张拒绝；
    /// 任意一张在途即为「拍摄中」；名额释放后立刻可再拍。
    func testInFlightPhotoGateAllowsUpToThreeConcurrentCaptures() throws {
        var gate = InFlightPhotoGate()
        XCTAssertFalse(gate.isCapturing)

        try gate.begin()
        XCTAssertTrue(gate.isCapturing, "任意一张在途即为拍摄中")
        try gate.begin()
        try gate.begin()
        XCTAssertThrowsError(try gate.begin()) { error in
            XCTAssertEqual(error as? CameraSessionError, .busy)
        }

        // 名额空出立刻可再拍：连拍节奏不被上一张的编码拖住。
        gate.end()
        try gate.begin()
        XCTAssertTrue(gate.isCapturing)
        gate.end()
        gate.end()
        gate.end()
        XCTAssertFalse(gate.isCapturing, "全部完成后不再处于拍摄中")
    }

    /// 多余的 end 不应把计数打成负数——负数会把「任意在途」判断与上限逻辑永久搞坏。
    func testInFlightPhotoGateClampsExtraEnd() throws {
        var gate = InFlightPhotoGate()
        gate.end()
        gate.end()
        XCTAssertFalse(gate.isCapturing)
        try gate.begin()
        XCTAssertTrue(gate.isCapturing, "被夹回 0 后闸门仍可正常放行")
    }

    /// 在途上限与本 App 的资源护栏契约一致。
    func testInFlightPhotoGateLimitIsThree() {
        XCTAssertEqual(InFlightPhotoGate.limit, 3)
    }
}
