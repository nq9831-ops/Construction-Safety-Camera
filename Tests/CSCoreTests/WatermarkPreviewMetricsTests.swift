import XCTest
import CoreGraphics
@testable import CSCore

/// 取景器上水印预览的换算测试。
///
/// 这里的判断很实际：真实水印按画幅烧录（4032 宽的图上 41pt），
/// 折算到 390pt 宽的取景器上只有约 4pt——照搬比例等于看不见。
/// 所以预览要「保持相对位置与行序、字号取可读下限」，
/// 是个近似预览，不是逐像素预览。这条取舍必须写进测试，否则后人会以为是 bug。
final class WatermarkPreviewMetricsTests: XCTestCase {

    /// 手机竖屏取景器的常见宽度。
    private let phonePreview = CGSize(width: 390, height: 700)

    func testFontSizeNeverFallsBelowReadableMinimum() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertGreaterThanOrEqual(
            metrics.fontSize, WatermarkPreviewMetrics.minimumReadableFontSize,
            "预览水印不能按真实比例缩到 4pt——那样用户什么也看不到"
        )
    }

    /// 取景器越宽，预览字号可以按比例更大，但同样不低于可读下限。
    func testWiderPreviewGetsLargerFont() {
        let narrow = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 700)
        )
        let wide = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 1000, height: 700)
        )
        XCTAssertGreaterThan(wide.fontSize, narrow.fontSize)
    }

    /// 行高跟着字号走，固定 1.35 倍：太密会叠字，太疏则占掉太多画面。
    func testLineHeightFollowsFontSize() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertEqual(metrics.lineHeight, metrics.fontSize * WatermarkLayout.defaultLineHeightRatio, accuracy: 0.01)
    }

    /// 左右内边距按预览宽度的 4%，并夹在 12…32 之间（与渲染器同一套规则）。
    func testHorizontalInsetMatchesRendererRule() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: phonePreview)
        XCTAssertGreaterThanOrEqual(metrics.horizontalInset, 12)
        XCTAssertLessThanOrEqual(metrics.horizontalInset, 32)
    }

    /// 位置必须跟随布局设置：水印在顶部时，预览的锚点也要在顶部。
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

    /// 用户选过字段时，预览只显示那些字段，且顺序一致。
    func testFieldOrderIsCarriedThrough() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(fieldOrder: ["时间", "检查项"]),
            previewSize: phonePreview
        )
        XCTAssertEqual(metrics.fieldOrder, ["时间", "检查项"])
    }

    /// 非法预览尺寸不能算出负数或 0 字号。
    func testInvalidPreviewSizeFallsBackToMinimumFont() {
        let metrics = WatermarkPreviewMetrics(layout: WatermarkLayout(), previewSize: .zero)
        XCTAssertEqual(metrics.fontSize, WatermarkPreviewMetrics.minimumReadableFontSize, accuracy: 0.01)
    }

    // MARK: - 横竖屏

    /// 竖屏检测：高大于宽。
    func testPortraitOrientationDetected() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 390, height: 700)
        )
        XCTAssertEqual(metrics.orientation, .portrait)
    }

    /// 横屏检测：宽大于高。
    func testLandscapeOrientationDetected() {
        let metrics = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 844, height: 390)
        )
        XCTAssertEqual(metrics.orientation, .landscape)
    }

    /// 横屏时水印不能占满整条边——否则一条长文案会从画面左端拉到右端，挡住主体。
    func testLandscapeLimitsWatermarkWidth() {
        let landscape = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 844, height: 390)
        )
        XCTAssertLessThanOrEqual(landscape.maxLineWidth, 844 * 0.5 + 0.5)
        XCTAssertLessThan(landscape.maxLineWidth, 844 * 0.9, "横屏不该沿用竖屏的 90% 宽度")
    }

    /// 竖屏保留 90% 宽度：一行字段本来就长，给窄了会折行。
    func testPortraitKeepsWideWatermark() {
        let portrait = WatermarkPreviewMetrics(
            layout: WatermarkLayout(),
            previewSize: CGSize(width: 390, height: 700)
        )
        XCTAssertGreaterThan(portrait.maxLineWidth, 390 * 0.8)
    }

    /// 朝向变化不该影响字号换算规则（字号只看宽度）。
    func testOrientationDoesNotChangeFontRule() {
        let portrait = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 700)
        )
        let landscape = WatermarkPreviewMetrics(
            layout: WatermarkLayout(), previewSize: CGSize(width: 390, height: 200)
        )
        XCTAssertEqual(portrait.fontSize, landscape.fontSize, accuracy: 0.01)
    }

    // MARK: - 预览行截断

    /// 真机实测：七行满不透明度压在取景器上，占掉近三分之一高度。
    /// 预览只保留前两行（时间 + 检查项），其余收成一行计数提示。
    func testPreviewKeepsOnlyFirstTwoLines() {
        let lines = ["时间 2026-12-15", "工程 A", "地点 B", "栏目 C", "检查项 D"]
        let preview = WatermarkPreviewMetrics.previewLines(from: lines)
        XCTAssertEqual(preview.count, 3, "两行内容 + 一行省略提示")
        XCTAssertEqual(preview[0], "时间 2026-12-15")
        XCTAssertEqual(preview[1], "工程 A")
        XCTAssertTrue(preview[2].contains("3"), "省略行要说还剩几项")
    }

    /// 不超过两行时原样返回，不加省略提示。
    func testShortListIsNotTruncated() {
        let lines = ["时间 X", "检查项 Y"]
        XCTAssertEqual(WatermarkPreviewMetrics.previewLines(from: lines), lines)
    }

    /// 空列表不能产出一行孤零零的省略提示。
    func testEmptyListStaysEmpty() {
        XCTAssertTrue(WatermarkPreviewMetrics.previewLines(from: []).isEmpty)
    }
}
