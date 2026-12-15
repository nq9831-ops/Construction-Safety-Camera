import XCTest
import CoreGraphics
@testable import CSCore

/// 「字段自由选择」的回归测试（PRD 追加需求：天气、经纬度、施工地点、工程名称、
/// 拍摄时间、备注等信息自由选择）。
///
/// 判据刻意用**像素**而不是「配置被读到了」：字段顺序与取舍最终必须体现为
/// 烧进图里的字节变化，否则只是数据结构上的一行赋值，用户看不到任何区别。
final class WatermarkFieldSelectionTests: XCTestCase {

    /// 字号标尺 24 下 160×120 只装得下 2 行（maxLines=可用高/行高），
    /// 全量 4 行会被截成与子集相同的前 2 行——画布必须容得下全部字段。
    private let canvasSize = CGSize(width: 600, height: 480)

    private func makeImage() -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(canvasSize.width),
            height: Int(canvasSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(origin: .zero, size: canvasSize))
        return context.makeImage()!
    }

    private func fields() -> [WatermarkField] {
        [
            WatermarkField(label: "时间", value: "2026-12-14 09:24"),
            WatermarkField(label: "工程", value: "工地A"),
            WatermarkField(label: "地点", value: "2#楼东侧"),
            WatermarkField(label: "检查项", value: "临边防护缺失"),
        ]
    }

    /// 两图逐字节比较。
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

    // MARK: - 测试

    /// 只选两项时，输出必须与「全部四项」不同——说明筛选真的生效了。
    func testSelectingSubsetChangesPixels() {
        let image = makeImage()
        let all = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let subset = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间", "工程"])
        )
        XCTAssertFalse(pixelsEqual(all, subset), "少画两行，像素必须不同")
    }

    /// 强断言：选了子集，输出必须**等于**「只传这个子集」的渲染结果。
    ///
    /// 只断言「与全量不同」是不够的——一个只排序、不过滤的错误实现同样会让像素变化
    /// （顺序被打乱），旧断言照样通过。这条等价性断言才真正把「筛选」钉死。
    func testSubsetSelectionEqualsRenderingOnlyThoseFields() {
        let image = makeImage()
        let selected = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间", "工程"])
        )
        let onlyThose = WatermarkRenderer.render(
            image: image,
            fields: [
                WatermarkField(label: "时间", value: "2026-12-14 09:24"),
                WatermarkField(label: "工程", value: "工地A"),
            ],
            layout: WatermarkLayout()
        )
        XCTAssertTrue(pixelsEqual(selected, onlyThose), "筛选后的渲染应等价于只传入这些字段")
    }

    /// 一个都不选 = 不画水印，输出与原图像素一致。
    func testEmptySelectionLeavesImageUntouched() {
        let image = makeImage()
        let rendered = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: [])
        )
        XCTAssertTrue(pixelsEqual(image, rendered), "空选择应原样返回原图")
    }

    /// 顺序必须跟着 `fieldOrder` 走：正序与逆序渲染出来的图不同。
    func testOrderFollowsFieldOrder() {
        let image = makeImage()
        let forward = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间", "检查项"])
        )
        let reversed = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["检查项", "时间"])
        )
        XCTAssertFalse(pixelsEqual(forward, reversed), "换了顺序，行位置就变，像素必须不同")
    }

    /// 指定了不存在的字段：忽略它，不崩、也不额外画一行。
    func testUnknownFieldKeyIsIgnored() {
        let image = makeImage()
        let withUnknown = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间", "不存在的字段"])
        )
        let onlyOne = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间"])
        )
        XCTAssertTrue(pixelsEqual(withUnknown, onlyOne), "未知字段应被忽略")
    }

    /// 不指定 `fieldOrder` 时行为不变（全部按传入顺序）——存量调用方不受影响。
    func testNilFieldOrderKeepsLegacyBehavior() {
        let image = makeImage()
        let implicit = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout()
        )
        let explicit = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fieldOrder: ["时间", "工程", "地点", "检查项"])
        )
        XCTAssertTrue(pixelsEqual(implicit, explicit), "nil 应等价于「全部按原顺序」")
    }
}
