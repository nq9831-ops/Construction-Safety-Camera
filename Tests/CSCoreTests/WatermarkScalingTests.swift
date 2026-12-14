import XCTest
@testable import CSCore

/// 水印按画幅缩放的测试。
///
/// 这是真机上暴露的问题：`.photo` 预设出的是 4032×3024，而水印字号默认 11pt。
/// 11px 的字铺在 4032px 宽的画面里只占 0.27%——远看就是一条糊线，
/// 用户自然说「水印显示有问题」。字号必须跟着画幅走。
final class WatermarkScalingTests: XCTestCase {

    /// 参考宽下不做任何缩放：1080 宽的图就是默认 11pt。
    func testReferenceWidthKeepsDefaultSize() {
        let scaled = WatermarkLayout().scaledForImageWidth(1080)
        XCTAssertEqual(scaled.resolvedFontSize, WatermarkLayout.defaultFontSize, accuracy: 0.01)
    }

    /// 12MP 原图（4032 宽）应放大到约 3.73 倍。
    func testFullResolutionImageScalesUp() {
        let scaled = WatermarkLayout().scaledForImageWidth(4032)
        let expected = WatermarkLayout.defaultFontSize * (4032.0 / 1080.0)
        XCTAssertEqual(scaled.resolvedFontSize, expected, accuracy: 0.5)
    }

    /// 小图不缩小：低于参考宽时保持原字号，否则缩略图上会小到不可读。
    func testSmallImageIsNotShrunk() {
        let scaled = WatermarkLayout().scaledForImageWidth(540)
        XCTAssertEqual(scaled.resolvedFontSize, WatermarkLayout.defaultFontSize, accuracy: 0.01)
    }

    /// 显式指定的行高与内边距要一起缩放，否则字放大了、行距没跟上，行会叠在一起。
    func testLineHeightAndInsetScaleTogether() {
        let layout = WatermarkLayout(horizontalInset: 16, lineHeight: 20)
        let scaled = layout.scaledForImageWidth(2160)  // 2×
        XCTAssertEqual(scaled.resolvedLineHeight(), 40, accuracy: 0.5)
        XCTAssertEqual(scaled.horizontalInset ?? 0, 32, accuracy: 0.5)
    }

    /// 非法宽度（0 或负）不能把字号算成 0——那等于水印消失。
    func testInvalidWidthFallsBackToDefault() {
        let scaled = WatermarkLayout().scaledForImageWidth(0)
        XCTAssertEqual(scaled.resolvedFontSize, WatermarkLayout.defaultFontSize, accuracy: 0.01)
    }

    /// 位置与字段顺序这些非尺寸属性必须原样保留。
    func testNonSizeAttributesArePreserved() {
        let layout = WatermarkLayout(position: .top, fieldOrder: ["时间", "工程"])
        let scaled = layout.scaledForImageWidth(2160)
        XCTAssertEqual(scaled.position, .top)
        XCTAssertEqual(scaled.fieldOrder, ["时间", "工程"])
    }
}
