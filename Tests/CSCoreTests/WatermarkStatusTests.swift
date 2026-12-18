import XCTest
import CoreGraphics
@testable import CSCore

/// 水印首行「施工中」状态大字的回归测试。
///
/// 锚点：`statusTitle` 默认 `nil`，渲染输出必须与未引入该字段之前逐像素一致；
/// 一旦设置，首行必须以更大字号烧进画面（像素必然改变）。
final class WatermarkStatusTests: XCTestCase {

    private func makeImage(width: Int = 600, height: Int = 480) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func pixelsEqual(_ a: CGImage, _ b: CGImage) -> Bool {
        func bytes(_ image: CGImage) -> [UInt8] {
            let count = image.height * image.bytesPerRow
            var buffer = [UInt8](repeating: 0, count: count)
            let context = CGContext(
                data: &buffer,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return buffer
        }
        return bytes(a) == bytes(b)
    }

    private func fields() -> [WatermarkField] {
        [
            WatermarkField(label: "时间", value: "2026-12-15 10:43:46"),
            WatermarkField(label: "工程", value: "厦沙高速"),
        ]
    }

    /// 默认 nil = 不画状态行：与显式不传完全一致（存量行为锚点）。
    func testDefaultLayoutHasNoStatus() {
        XCTAssertNil(WatermarkLayout().resolvedStatusTitle)
    }

    /// 空白状态文本视为未设置，不占行。
    func testBlankStatusIsIgnored() {
        let layout = WatermarkLayout(statusTitle: "   ")
        XCTAssertNil(layout.resolvedStatusTitle)
    }

    /// 设置状态行后，输出必须与不带状态行的渲染不同（真的画了东西）。
    func testStatusChangesPixels() {
        let image = makeImage()
        let plain = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let withStatus = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(statusTitle: "施工中")
        )
        XCTAssertFalse(pixelsEqual(plain, withStatus), "状态大字必须烧进像素")
    }

    /// 空白状态与 nil 输出一致（不会画出一行空底衬）。
    func testBlankStatusRendersSameAsNone() {
        let image = makeImage()
        let none = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let blank = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(statusTitle: " \n ")
        )
        XCTAssertTrue(pixelsEqual(none, blank))
    }

    /// 状态字号 = 字段字号 ×2，行高 1.25 倍状态字号。
    func testStatusMetricsScale() {
        let layout = WatermarkLayout()
        XCTAssertEqual(layout.resolvedStatusFontSize, layout.resolvedFontSize * 2, accuracy: 0.01)
        XCTAssertEqual(layout.resolvedStatusLineHeight, layout.resolvedStatusFontSize * 1.25, accuracy: 0.01)
    }

    /// 状态行必须比字段行高出一截（大字的视觉锚点），且底衬为它留位。
    func testStatusOccupiesTallerSlotThanFields() {
        let layout = WatermarkLayout()
        XCTAssertGreaterThan(layout.resolvedStatusLineHeight, layout.resolvedLineHeight())
    }
}
