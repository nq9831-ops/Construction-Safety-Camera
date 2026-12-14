import XCTest
import CoreGraphics
@testable import CSCore

/// 录制画幅比例的测试。
///
/// 判断标准有三条，写成测试而不是靠肉眼：
/// 1. 裁切**不放大**——结果必须落在源尺寸内，否则等于把画面拉糊；
/// 2. 保持目标比例（1:1 / 4:3 / 16:9）；
/// 3. 宽高必须是偶数——视频编码器遇到奇数尺寸会直接失败或静默降级。
final class VideoAspectTests: XCTestCase {

    /// 常见的 4:3 传感器输出。
    private let source43 = CGSize(width: 1440, height: 1080)

    func testSquareCropsWidthAndKeepsHeight() {
        let size = VideoAspect.square.croppedSize(from: source43)
        XCTAssertEqual(size.width, 1080, accuracy: 2)
        XCTAssertEqual(size.height, 1080, accuracy: 2)
    }

    func testWideCropsHeightLessThanWidth() {
        let size = VideoAspect.wide.croppedSize(from: source43)
        // 16:9 从 4:3 里裁：保持宽，压高度 → 1440 × 810
        XCTAssertEqual(size.width, 1440, accuracy: 2)
        XCTAssertEqual(size.height, 810, accuracy: 2)
    }

    func testStandardAspectKeepsSourceSize() {
        let size = VideoAspect.standard.croppedSize(from: source43)
        XCTAssertEqual(size.width, 1440, accuracy: 2)
        XCTAssertEqual(size.height, 1080, accuracy: 2)
    }

    /// 三条比例各自的比例误差都要在容忍范围内。
    func testResultMatchesTargetRatio() {
        for aspect in VideoAspect.allCases {
            let size = aspect.croppedSize(from: source43)
            let actual = size.width / size.height
            XCTAssertEqual(
                actual, aspect.ratio,
                accuracy: aspect.ratio * 0.02,
                "\(aspect.title) 的裁切结果比例不对"
            )
        }
    }

    /// 编码器要求偶数宽高。
    func testOutputDimensionsAreEven() {
        // 故意用奇数源，逼裁切结果落在奇数上
        let odd = CGSize(width: 1443, height: 1081)
        for aspect in VideoAspect.allCases {
            let size = aspect.croppedSize(from: odd)
            XCTAssertEqual(Int(size.width) % 2, 0, "\(aspect.title) 的宽必须是偶数")
            XCTAssertEqual(Int(size.height) % 2, 0, "\(aspect.title) 的高必须是偶数")
        }
    }

    /// 裁切不能放大：结果任何一边都不超过源。
    func testNeverUpscales() {
        for aspect in VideoAspect.allCases {
            let size = aspect.croppedSize(from: source43)
            XCTAssertLessThanOrEqual(size.width, source43.width, "\(aspect.title) 被放大了宽度")
            XCTAssertLessThanOrEqual(size.height, source43.height, "\(aspect.title) 被放大了高度")
        }
    }

    /// 竖屏源（前置摄像头或横置拍摄）也不能算出超出画面的尺寸。
    func testPortraitSourceIsHandled() {
        let portrait = CGSize(width: 1080, height: 1920)
        for aspect in VideoAspect.allCases {
            let size = aspect.croppedSize(from: portrait)
            XCTAssertLessThanOrEqual(size.width, portrait.width)
            XCTAssertLessThanOrEqual(size.height, portrait.height)
            XCTAssertGreaterThan(size.width, 0)
            XCTAssertGreaterThan(size.height, 0)
        }
    }

    /// 非法源尺寸不能除出 0 或负数。
    func testInvalidSourceReturnsZero() {
        XCTAssertEqual(VideoAspect.wide.croppedSize(from: .zero), .zero)
        XCTAssertEqual(VideoAspect.wide.croppedSize(from: CGSize(width: -10, height: 20)), .zero)
    }
}
