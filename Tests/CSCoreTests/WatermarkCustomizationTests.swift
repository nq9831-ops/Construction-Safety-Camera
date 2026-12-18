import XCTest
import CoreGraphics
@testable import CSCore

/// 水印样式自定义的回归测试（PRD 追加需求：字号、颜色、透明度、位置、自定义文案）。
///
/// 判据分层：
/// 1. 版式层（`WatermarkLayout`）——倍数、夹取、非法值兜底，纯计算，逐值断言；
/// 2. 像素层（`WatermarkRenderer`）——样式参数必须真的落到字节上，否则只是结构体里
///    多了一个没人读的字段；
/// 3. 持久层（`WatermarkStyle`）——JSON 往返与坏数据不崩。
///
/// 另有一条「默认值不改」的守门测试：老用户的存量照片与预览必须像素不变。
final class WatermarkCustomizationTests: XCTestCase {

    private let canvasSize = CGSize(width: 240, height: 180)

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
        ]
    }

    /// 逐字节比较两张图。
    private func pixelsEqual(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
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

    // MARK: - 默认值不改

    /// 老用户什么都不设时，必须与改动前完全一致。
    func testDefaultsAreUnchanged() {
        let layout = WatermarkLayout()
        XCTAssertEqual(layout.resolvedFontSize, WatermarkLayout.defaultFontSize)
        XCTAssertEqual(layout.resolvedFontScale, 1.0)
        XCTAssertEqual(layout.resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(layout.resolvedBackdropOpacity, WatermarkLayout.defaultBackdropOpacity)
        XCTAssertTrue(layout.resolvedExtraLines.isEmpty)
        XCTAssertEqual(layout.position, .bottom)
        XCTAssertEqual(layout.fontSize, WatermarkLayout.defaultFontSize)
        XCTAssertEqual(layout.backdropOpacity, WatermarkLayout.defaultBackdropOpacity)
    }

    /// 默认版式渲染出的像素与「显式写出全部默认值」一致。
    func testDefaultLayoutRenderingMatchesExplicitDefaults() {
        let image = makeImage()
        let implicit = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let explicit = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(
                fontSize: WatermarkLayout.defaultFontSize,
                backdropOpacity: WatermarkLayout.defaultBackdropOpacity,
                fontScale: 1.0,
                textColorHex: "#FFFFFF",
                extraLines: []
            )
        )
        XCTAssertTrue(pixelsEqual(implicit, explicit), "默认值不能被新参数悄悄改掉")
    }

    // MARK: - 字号倍数

    func testFontScaleMultipliesResolvedFontSize() {
        XCTAssertEqual(
            WatermarkLayout(fontScale: 1.5).resolvedFontSize,
            WatermarkLayout.defaultFontSize * 1.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WatermarkLayout(fontScale: 0.5).resolvedFontSize,
            WatermarkLayout.defaultFontSize * 0.5,
            accuracy: 0.0001
        )
    }

    func testFontScaleIsClampedIntoRange() {
        XCTAssertEqual(
            WatermarkLayout(fontScale: 9).resolvedFontSize,
            WatermarkLayout.defaultFontSize * 2.0,
            accuracy: 0.0001,
            "超过 2.0 倍要夹回 2.0"
        )
        XCTAssertEqual(
            WatermarkLayout(fontScale: 0.1).resolvedFontSize,
            WatermarkLayout.defaultFontSize * 0.5,
            accuracy: 0.0001,
            "低于 0.5 倍要夹回 0.5"
        )
        XCTAssertEqual(
            WatermarkLayout(fontScale: .nan).resolvedFontSize,
            WatermarkLayout.defaultFontSize,
            accuracy: 0.0001,
            "非有限倍数退回默认 1.0"
        )
        XCTAssertEqual(
            WatermarkLayout(fontScale: -.infinity).resolvedFontSize,
            WatermarkLayout.defaultFontSize,
            accuracy: 0.0001
        )
    }

    /// 按画幅放大时倍数只能算一次——`scaledForImageWidth` 已经把生效字号写进
    /// `fontSize`，若再乘一次 `fontScale`，2 倍字号在 4K 图上会变成 4 倍。
    func testScalingForImageWidthAppliesFontScaleOnce() {
        let layout = WatermarkLayout(fontScale: 2.0)
        let scaled = layout.scaledForImageWidth(WatermarkLayout.referenceWidth * 2)
        XCTAssertEqual(
            scaled.resolvedFontSize,
            WatermarkLayout.defaultFontSize * 2.0 * 2.0,
            accuracy: 0.01,
            "倍数 ×2、画幅 ×2，生效字号应是 11×2×2"
        )
    }

    /// 字号倍数必须真的改变像素。
    func testFontScaleChangesPixels() {
        let image = makeImage()
        let small = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fontScale: 0.7)
        )
        let large = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(fontScale: 1.8)
        )
        XCTAssertFalse(pixelsEqual(small, large), "字号不同，像素必须不同")
    }

    // MARK: - 自定义文案行

    func testExtraLinesAppendedAfterFields() {
        let layout = WatermarkLayout(extraLines: ["内部资料", "禁止外传"])
        let texts = layout.resolvedLineTexts(for: fields())
        XCTAssertEqual(texts.count, 4, "两行字段 + 两行自定义文案")
        XCTAssertEqual(texts[0], "时间  2026-12-14 09:24")
        XCTAssertEqual(texts[1], "工程  工地A")
        XCTAssertEqual(texts[2], "内部资料")
        XCTAssertEqual(texts[3], "禁止外传")
    }

    /// 自定义文案不能顶掉字段：只选一行字段时，字段那一行仍要在。
    func testExtraLinesDoNotOverrideFields() {
        let layout = WatermarkLayout(fieldOrder: ["时间"], extraLines: ["内部资料"])
        let texts = layout.resolvedLineTexts(for: fields())
        XCTAssertEqual(texts, ["时间  2026-12-14 09:24", "内部资料"])
    }

    /// 自定义文案不受字段顺序表约束：即使 fieldOrder 里没有它，也照样追加。
    func testExtraLinesSurviveEmptyFieldOrder() {
        let layout = WatermarkLayout(fieldOrder: [], extraLines: ["无字段时的说明行"])
        XCTAssertEqual(layout.resolvedLineTexts(for: fields()), ["无字段时的说明行"])
    }

    /// 空白行不产生空行（不占高度、不撑大底衬）。
    func testEmptyExtraLinesProduceNoBlankLines() {
        let image = makeImage()
        let none = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let blanks = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(extraLines: ["", "   ", "\n", "\t \n"])
        )
        XCTAssertTrue(pixelsEqual(none, blanks), "空白自定义行不应产生任何像素变化")
        XCTAssertEqual(WatermarkLayout(extraLines: ["", "  ", "\n"]).resolvedExtraLines, [])
        XCTAssertEqual(WatermarkLayout().resolvedLineTexts(for: fields()).count, 2)
    }

    func testExtraLinesAreTrimmed() {
        XCTAssertEqual(
            WatermarkLayout(extraLines: ["  内部资料 \n", "", "  禁止外传"]).resolvedExtraLines,
            ["内部资料", "禁止外传"]
        )
    }

    /// 自定义文案必须真的画进图里。
    func testExtraLinesChangePixels() {
        let image = makeImage()
        let plain = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let withExtra = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(extraLines: ["内部资料"])
        )
        XCTAssertFalse(pixelsEqual(plain, withExtra), "多画一行，像素必须不同")
    }

    // MARK: - 文字颜色

    func testValidTextColorIsKept() {
        XCTAssertEqual(WatermarkLayout(textColorHex: "#FFCC00").resolvedTextColorHex, "#FFCC00")
        XCTAssertEqual(WatermarkLayout(textColorHex: "ffcc00").resolvedTextColorHex, "#FFCC00")
        XCTAssertEqual(WatermarkLayout(textColorHex: " #FF0000 ").resolvedTextColorHex, "#FF0000")
    }

    func testIllegalTextColorFallsBackToDefault() {
        XCTAssertEqual(WatermarkLayout(textColorHex: "").resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(WatermarkLayout(textColorHex: "紫色").resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(WatermarkLayout(textColorHex: "#12345").resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(WatermarkLayout(textColorHex: "#GGGGGG").resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(WatermarkLayout(textColorHex: "#+FFFFFF").resolvedTextColorHex, "#FFFFFF")
        XCTAssertEqual(
            WatermarkLayout().resolvedTextColorHex,
            WatermarkLayout.defaultTextColorHex,
            "非法值必须退回默认白"
        )
    }

    /// 颜色必须真的落到像素上：红色字与白字渲染结果不同。
    func testTextColorChangesPixels() {
        let image = makeImage()
        let white = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(textColorHex: "#FFFFFF")
        )
        let red = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(textColorHex: "#FF0000")
        )
        let illegal = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(textColorHex: "不是颜色")
        )
        XCTAssertFalse(pixelsEqual(white, red), "换了字色，像素必须不同")
        XCTAssertTrue(pixelsEqual(white, illegal), "非法字色应等同默认白")
    }

    // MARK: - 底衬透明度

    func testBackdropOpacityFallsBackAndClamps() {
        XCTAssertEqual(
            WatermarkLayout(backdropOpacity: .nan).resolvedBackdropOpacity,
            WatermarkLayout.defaultBackdropOpacity,
            "NaN 退回默认值"
        )
        XCTAssertEqual(
            WatermarkLayout(backdropOpacity: .infinity).resolvedBackdropOpacity,
            WatermarkLayout.defaultBackdropOpacity
        )
        XCTAssertEqual(WatermarkLayout(backdropOpacity: 5).resolvedBackdropOpacity, 1)
        XCTAssertEqual(WatermarkLayout(backdropOpacity: -2).resolvedBackdropOpacity, 0)
        XCTAssertEqual(WatermarkLayout(backdropOpacity: 0).resolvedBackdropOpacity, 0)
    }

    /// 出厂默认不画底衬（用户要求 0%）：默认版式与显式 0 逐像素一致。
    func testDefaultBackdropIsTransparent() {
        XCTAssertEqual(WatermarkLayout.defaultBackdropOpacity, 0)
        XCTAssertEqual(WatermarkStyle().backdropOpacity, 0)
        let image = makeImage()
        let rendered = WatermarkRenderer.render(image: image, fields: fields(), layout: WatermarkLayout())
        let explicitZero = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(backdropOpacity: 0)
        )
        XCTAssertTrue(pixelsEqual(rendered, explicitZero))
    }

    /// 底衬滑到非 0 时必须真的画出来（设置不忽略）。
    func testNonZeroBackdropOpacityChangesPixels() {
        let image = makeImage()
        let opaque = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(backdropOpacity: 0.6)
        )
        let clear = WatermarkRenderer.render(
            image: image,
            fields: fields(),
            layout: WatermarkLayout(backdropOpacity: 0)
        )
        XCTAssertFalse(pixelsEqual(opaque, clear))
    }

    // MARK: - 状态大字自定义

    func testStatusTitleRoundTripsThroughJSONAndDecodesWithoutKey() throws {
        let style = WatermarkStyle(statusTitle: "整改中")
        let json = try XCTUnwrap(style.encodedJSON())
        XCTAssertEqual(WatermarkStyle.decoded(from: json).statusTitle, "整改中")
        // 旧版本存下来的样式串没有 statusTitle 键，必须照常解码。
        XCTAssertNil(WatermarkStyle.decoded(from: #"{"fontScale":1.2}"#).statusTitle)
    }

    func testStatusTitleOverridesDefaultOnlyWhenNotBlank() {
        let base = WatermarkLayout(statusTitle: "施工中")
        XCTAssertEqual(WatermarkStyle(statusTitle: "停工").applied(to: base).statusTitle, "停工")
        XCTAssertEqual(WatermarkStyle(statusTitle: "  ").applied(to: base).statusTitle, "施工中")
        XCTAssertEqual(WatermarkStyle().applied(to: base).statusTitle, "施工中")
        XCTAssertEqual(WatermarkStyle(statusTitle: "停工").applied(to: base).resolvedStatusTitle, "停工")
    }

    // MARK: - 持久化（WatermarkStyle ↔ JSON）

    func testStyleRoundTripsThroughJSON() throws {
        let style = WatermarkStyle(
            fontScale: 1.4,
            textColorHex: "#FFCC00",
            backdropOpacity: 0.25,
            extraLines: ["内部资料"],
            position: .top
        )
        let json = try XCTUnwrap(style.encodedJSON())
        let decoded = WatermarkStyle.decoded(from: json)
        XCTAssertEqual(decoded, style)
    }

    func testGarbageStyleJSONFallsBackToDefaults() {
        XCTAssertEqual(WatermarkStyle.decoded(from: nil), WatermarkStyle())
        XCTAssertEqual(WatermarkStyle.decoded(from: "not json"), WatermarkStyle())
        XCTAssertEqual(WatermarkStyle.decoded(from: "{}"), WatermarkStyle())
        XCTAssertEqual(WatermarkStyle.decoded(from: #"{"fontScale":"大"}"#), WatermarkStyle())
    }

    /// 样式应用到版式：样式里的值必须原样落到版式字段上。
    func testStyleAppliesToLayout() {
        let style = WatermarkStyle(
            fontScale: 1.25,
            textColorHex: "#FF0000",
            backdropOpacity: 0.1,
            extraLines: ["备注行"],
            position: .top
        )
        let layout = style.applied(to: WatermarkLayout(fieldOrder: ["时间"]))
        XCTAssertEqual(layout.fontScale, 1.25)
        XCTAssertEqual(layout.textColorHex, "#FF0000")
        XCTAssertEqual(layout.backdropOpacity, 0.1)
        XCTAssertEqual(layout.extraLines, ["备注行"])
        XCTAssertEqual(layout.position, .top)
        XCTAssertEqual(layout.fieldOrder, ["时间"], "应用样式不能丢掉字段顺序")
    }
}
