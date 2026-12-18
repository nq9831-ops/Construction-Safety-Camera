import CoreGraphics
import XCTest

@testable import CSCore

final class WatermarkTests: XCTestCase {

    private let width = 400
    private let height = 600

    // MARK: - 程序化素材（不依赖磁盘图）

    /// 生成纯色不透明位图。
    private func makeSolidImage(
        red: UInt8 = 255,
        green: UInt8 = 255,
        blue: UInt8 = 255
    ) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(
            srgbRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: 1
        ))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// 逐像素 RGBA 字节，行序自上而下。
    private func rgbaBytes(_ image: CGImage) -> [UInt8] {
        let w = image.width
        let h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            guard let context else { return }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// 指定视觉行区间内 RGB 三通道的平均绝对差，归一化到 0…1（即 差值/255）。
    private func meanDifference(
        _ lhs: [UInt8],
        _ rhs: [UInt8],
        rows: Range<Int>,
        imageWidth: Int
    ) -> Double {
        var total = 0.0
        var count = 0
        for row in rows {
            for x in 0..<imageWidth {
                let index = (row * imageWidth + x) * 4
                for channel in 0..<3 {
                    total += abs(Double(lhs[index + channel]) - Double(rhs[index + channel]))
                    count += 1
                }
            }
        }
        guard count > 0 else { return 0 }
        return total / Double(count) / 255.0
    }

    private var topHalf: Range<Int> { 0..<(height / 2) }
    private var bottomHalf: Range<Int> { (height / 2)..<height }

    /// 差异阈值：5/255。
    private let threshold = 5.0 / 255.0

    private func sampleFields() -> [WatermarkField] {
        [
            WatermarkField(label: "拍摄时间", value: "2025-03-18 09:24"),
            WatermarkField(label: "施工区域", value: "2#楼东侧临边"),
            WatermarkField(label: "检查项", value: "临边防护缺失"),
        ]
    }

    // MARK: - 尺寸

    func testOutputSizeMatchesInput() {
        let source = makeSolidImage()
        let output = WatermarkRenderer.render(
            image: source,
            fields: sampleFields(),
            layout: WatermarkLayout()
        )

        XCTAssertEqual(output.width, source.width, "输出宽度应与原图一致")
        XCTAssertEqual(output.height, source.height, "输出高度应与原图一致")
    }

    // MARK: - bottom 着色

    func testBottomWatermarkChangesBottomHalf() {
        let source = makeSolidImage()
        // 本测试验证位置语义；默认底衬已是 0（不画），白字需要底衬才压得住浅色背景。
        let output = WatermarkRenderer.render(
            image: source,
            fields: sampleFields(),
            layout: WatermarkLayout(position: .bottom, backdropOpacity: 0.6)
        )

        let before = rgbaBytes(source)
        let after = rgbaBytes(output)

        let bottomDiff = meanDifference(before, after, rows: bottomHalf, imageWidth: width)
        let topDiff = meanDifference(before, after, rows: topHalf, imageWidth: width)

        XCTAssertGreaterThan(bottomDiff, threshold, "底部的下半区应被水印改变")
        XCTAssertLessThan(topDiff, 0.0005, "bottom 版式不应触碰上半区")
    }

    // MARK: - 空字段不留下任何痕迹

    func testEmptyFieldsReturnPixelIdenticalImage() {
        let source = makeSolidImage()
        let output = WatermarkRenderer.render(
            image: source,
            fields: [],
            layout: WatermarkLayout()
        )

        let before = rgbaBytes(source)
        let after = rgbaBytes(output)
        XCTAssertEqual(before, after, "字段为空时输出必须与原图逐点一致")
    }

    func testBlankValuesAreSkippedWithoutPixelChange() {
        let source = makeSolidImage()
        let output = WatermarkRenderer.render(
            image: source,
            fields: [
                WatermarkField(label: "拍摄时间", value: "   "),
                WatermarkField(label: "", value: "\n"),
            ],
            layout: WatermarkLayout()
        )

        XCTAssertEqual(
            rgbaBytes(source),
            rgbaBytes(output),
            "值全为空白的字段不应占行、不应画出底衬"
        )
    }

    // MARK: - 超长文本

    func testVeryLongChineseValueDoesNotCrashAndKeepsSize() {
        let source = makeSolidImage()
        let longValue = String(repeating: "临边防护缺失未设置警示标志", count: 35)
        XCTAssertGreaterThan(longValue.count, 400, "测试素材应为超长中文值")

        let output = WatermarkRenderer.render(
            image: source,
            fields: [
                WatermarkField(label: "检查项", value: longValue),
                WatermarkField(label: "备注", value: longValue),
            ],
            // 同上：验证超长文本的截断与位置，白字需要底衬才可在浅色图上度量。
            layout: WatermarkLayout(position: .bottom, backdropOpacity: 0.6)
        )

        XCTAssertEqual(output.width, source.width, "超长文本不应改变输出宽度")
        XCTAssertEqual(output.height, source.height, "超长文本不应改变输出高度")

        let diff = meanDifference(
            rgbaBytes(source),
            rgbaBytes(output),
            rows: bottomHalf,
            imageWidth: width
        )
        XCTAssertGreaterThan(diff, threshold, "超长文本仍应烧录进下半区")
    }

    // MARK: - top / bottom 的差异区域

    func testTopAndBottomDifferInRespectiveHalves() {
        let source = makeSolidImage()
        let fields = sampleFields()
        let before = rgbaBytes(source)

        let topOutput = WatermarkRenderer.render(
            image: source,
            fields: fields,
            layout: WatermarkLayout(position: .top, backdropOpacity: 0.6)
        )
        let bottomOutput = WatermarkRenderer.render(
            image: source,
            fields: fields,
            layout: WatermarkLayout(position: .bottom, backdropOpacity: 0.6)
        )

        let afterTop = rgbaBytes(topOutput)
        let afterBottom = rgbaBytes(bottomOutput)

        let topVersionUpper = meanDifference(before, afterTop, rows: topHalf, imageWidth: width)
        let topVersionLower = meanDifference(before, afterTop, rows: bottomHalf, imageWidth: width)
        let bottomVersionUpper = meanDifference(before, afterBottom, rows: topHalf, imageWidth: width)
        let bottomVersionLower = meanDifference(before, afterBottom, rows: bottomHalf, imageWidth: width)

        XCTAssertGreaterThan(topVersionUpper, threshold, "top 版式的差异应落在上半区")
        XCTAssertLessThan(topVersionLower, 0.0005, "top 版式不应触碰下半区")
        XCTAssertLessThan(bottomVersionUpper, 0.0005, "bottom 版式不应触碰上半区")
        XCTAssertGreaterThan(bottomVersionLower, threshold, "bottom 版式的差异应落在下半区")
    }

    // MARK: - 防伪二维码

    /// 带 qrPayload 时像素必须与不带时不同——防伪码得真的画上去。
    func testQRPayloadChangesPixels() {
        let source = makeSolidImage()
        let fields = sampleFields()
        let layout = WatermarkLayout(position: .bottom)

        let withoutQR = WatermarkRenderer.render(
            image: source, fields: fields, layout: layout, qrPayload: nil
        )
        let withQR = WatermarkRenderer.render(
            image: source, fields: fields, layout: layout, qrPayload: "abc123def456"
        )

        XCTAssertEqual(withQR.width, source.width)
        XCTAssertEqual(withQR.height, source.height)

        let before = rgbaBytes(withoutQR)
        let after = rgbaBytes(withQR)
        let diff = meanDifference(before, after, rows: 0..<height, imageWidth: width)
        XCTAssertGreaterThan(diff, 0.0001, "带 qrPayload 的输出应与不带时不同")
    }

    /// 空串与 nil 等价：都不能改变像素，也不能因为「内容为空」去报错或崩。
    func testEmptyQRPayloadMatchesNil() {
        let source = makeSolidImage()
        let fields = sampleFields()
        let layout = WatermarkLayout()

        let nilQR = WatermarkRenderer.render(
            image: source, fields: fields, layout: layout, qrPayload: nil
        )
        let emptyQR = WatermarkRenderer.render(
            image: source, fields: fields, layout: layout, qrPayload: "   "
        )

        XCTAssertEqual(rgbaBytes(nilQR), rgbaBytes(emptyQR), "空白 qrPayload 应视同不画")
    }

    /// 二维码落在水印块的**另一侧**——同侧会与底衬重叠，扫不出来。
    func testQRFrameIsOnOppositeSideFromWatermark() {
        let size = CGSize(width: 400, height: 600)

        let bottomWatermark = QRCodeRenderer.frame(inCanvasOf: size, watermarkPosition: .bottom, inset: 16)
        XCTAssertGreaterThan(bottomWatermark.midY, size.height / 2, "水印在底 → 码在顶半区")

        let topWatermark = QRCodeRenderer.frame(inCanvasOf: size, watermarkPosition: .top, inset: 16)
        XCTAssertLessThan(topWatermark.midY, size.height / 2, "水印在顶 → 码在底半区")
    }

    /// 只有二维码、没有任何文字行时也要能画出来（不是早退返回原图）。
    func testQRPayloadWithNoVisibleTextStillDraws() {
        let source = makeSolidImage()
        // 空 fields + 空 layout 字段顺序 → 无文字行，但二维码应该照画。
        let layout = WatermarkLayout(fieldOrder: [])
        let rendered = WatermarkRenderer.render(
            image: source, fields: [], layout: layout, qrPayload: "payload"
        )

        let before = rgbaBytes(source)
        let after = rgbaBytes(rendered)
        let diff = meanDifference(before, after, rows: 0..<height, imageWidth: width)
        XCTAssertGreaterThan(diff, 0.0001, "即使没有文字行，二维码也要画上去")
    }
}

final class WatermarkFieldTests: XCTestCase {

    func testBlankValueIsEmpty() {
        XCTAssertTrue(WatermarkField(label: "拍摄时间", value: "").isEmpty)
        XCTAssertTrue(WatermarkField(label: "拍摄时间", value: " \n\t ").isEmpty)
        XCTAssertFalse(WatermarkField(label: "拍摄时间", value: "09:24").isEmpty)
    }

    func testDisplayTextJoinsLabelAndValue() {
        XCTAssertEqual(
            WatermarkField(label: "拍摄时间", value: " 2025-03-18 09:24 ").displayText,
            "拍摄时间  2025-03-18 09:24",
            "标签与值之间以两个空格分隔，值首尾空白应去掉"
        )
        XCTAssertEqual(
            WatermarkField(label: "", value: "2025-03-18").displayText,
            "2025-03-18",
            "无标签时只画值"
        )
    }
}
