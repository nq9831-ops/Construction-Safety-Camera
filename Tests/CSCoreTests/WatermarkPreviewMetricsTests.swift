import XCTest
import CoreGraphics
@testable import CSCore

/// 取景器上水印预览的换算测试。
///
/// 口径（v3 所见即所得）：预览 = 成图的**等比版**。字号、行高、内边距全部来自
/// 与成图同一函数 `WatermarkLayout.scaledForImageWidth(预览宽)`——没有再抬
/// 「可读下限」（字号标尺已放大到工程相机量级，等比即 ~8.7pt 可读）。
/// 屏上看到的与存下的：同一公式、同一行序、同一行宽比。
final class WatermarkPreviewMetricsTests: XCTestCase {

    /// 手机竖屏取景器的常见宽度。
    private let phonePreview = CGSize(width: 390, height: 700)

    /// 核心同源断言：预览字号 == 成图同函数在预览宽下的结果。
    func testFontSizeEqualsSameScalingFunctionAsRender() {
        let layout = WatermarkLayout()
        let metrics = WatermarkPreviewMetrics(layout: layout, previewSize: phonePreview)
        let expected = layout.resolvedFontSize * (phonePreview.width / WatermarkLayout.referenceWidth)
        XCTAssertEqual(metrics.fontSize, expected, accuracy: 0.01,
                       "预览字号 = 基础字号 × (预览宽/参考宽)——与成图放大同一比例公式")
    }

    /// 等比后屏上仍可读（≥8pt）——这是字号标尺 24 的存在理由。
    func testScaledFontStaysReadableOnPhoneWidth() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertGreaterThanOrEqual(metrics.fontSize, 8,
                                    "字号标尺 24 等比到 390 屏应约 8.7pt 可读")
    }

    /// 取景器越宽，预览字号按比例更大。
    func testWiderPreviewGetsLargerFont() {
        let narrow = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 700)
        )
        let wide = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 1000, height: 700)
        )
        XCTAssertGreaterThan(wide.fontSize, narrow.fontSize)
    }

    /// 行高跟着字号走，固定 1.4 倍。
    func testLineHeightFollowsFontSize() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertEqual(metrics.lineHeight, metrics.fontSize * WatermarkLayout.defaultLineHeightRatio, accuracy: 0.01)
    }

    /// 左右内边距按预览宽度的 4%，夹在 12…32（与渲染器同一套规则）。
    func testHorizontalInsetMatchesRendererRule() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertGreaterThanOrEqual(metrics.horizontalInset, 12)
        XCTAssertLessThanOrEqual(metrics.horizontalInset, 32)
    }

    /// 位置跟随布局设置。
    func testPositionFollowsLayout() {
        let top = WatermarkPreviewMetrics(
            layout: WatermarkLayout(position: .top), previewSize: phonePreview
        )
        XCTAssertEqual(top.position, .top)

        let bottom = WatermarkPreviewMetrics(
            layout: WatermarkLayout(position: .bottom), previewSize: phonePreview
        )
        XCTAssertEqual(bottom.position, .bottom)
    }

    /// 字段顺序原样传递。
    func testFieldOrderIsCarriedThrough() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(fieldOrder: ["时间", "检查项"]),
            previewSize: phonePreview
        )
        XCTAssertEqual(metrics.fieldOrder, ["时间", "检查项"])
    }

    /// 非法预览尺寸（零）→ 全零度量，不产生负值或假字号。
    func testZeroPreviewSizeYieldsZeroMetrics() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: .zero)
        XCTAssertEqual(metrics.fontSize, 0)
        XCTAssertEqual(metrics.lineHeight, 0)
        XCTAssertEqual(metrics.maxLineWidth, 0)
    }

    // MARK: - 横竖屏

    func testPortraitOrientationDetected() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 390, height: 700)
        )
        XCTAssertEqual(metrics.orientation, .portrait)
    }

    func testLandscapeOrientationDetected() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 844, height: 390)
        )
        XCTAssertEqual(metrics.orientation, .landscape)
    }

    /// 行宽上限 = 画幅宽 − 2×inset（与渲染器 backdropWidth 同公式，两种朝向一致）。
    func testMaxLineWidthMatchesRendererBackdropWidth() {
        for size in [CGSize(width: 390, height: 700), CGSize(width: 844, height: 390)] {
            let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: size)
            XCTAssertEqual(metrics.maxLineWidth, size.width - metrics.horizontalInset * 2, accuracy: 0.01)
        }
    }

    /// 朝向变化不影响字号换算（等比只看宽度）。
    func testOrientationDoesNotChangeFontRule() {
        let portrait = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 700)
        )
        let landscape = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 200)
        )
        XCTAssertEqual(portrait.fontSize, landscape.fontSize, accuracy: 0.01)
    }

    /// 行数上限与渲染器同公式：可用高度（画高−2×inset）/ 行高。
    func testMaxVisibleLinesMatchesRendererFormula() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        let expected = Int((phonePreview.height - metrics.horizontalInset * 2) / metrics.lineHeight)
        XCTAssertEqual(metrics.maxVisibleLines(canvasHeight: phonePreview.height), expected)
    }
}
