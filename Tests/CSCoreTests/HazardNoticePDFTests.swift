import XCTest
import CoreGraphics
@testable import CSCore

/// 隐患整改通知单（三联单 PDF）的版面契约：三联各一页、联名角标、
/// 照片与防伪二维码落位、样表字段文案形制。
final class HazardNoticePDFTests: XCTestCase {

    // MARK: - 夹具

    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }

    private var inspectionDate: Date {
        let calendar = fixedCalendar
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 19
        components.hour = 10
        return calendar.date(from: components)!
    }

    private func makeInfo(
        location: String? = "2#楼东侧 12 层临边",
        content: String = "临边防护栏杆缺失",
        advice: String? = "按 JGJ59-2011 补齐临边防护栏杆并挂警示牌",
        deadline: Date? = nil,
        photo: CGImage? = nil,
        qrPayload: String? = "abc123"
    ) -> HazardNoticeInfo {
        HazardNoticeInfo(
            number: "安字第 261219-01 号",
            inspectedUnit: "××劳务分包有限公司",
            inspectingUnit: "××项目部 安质部",
            inspectionDate: inspectionDate,
            location: location,
            content: content,
            rectificationAdvice: advice,
            deadline: deadline,
            issuedBy: "王工",
            headerLines: ["中铁十二局集团第×工程有限公司", "××高速公路×标段项目部"],
            beforePhoto: photo,
            qrPayload: qrPayload
        )
    }

    private func build(_ info: HazardNoticeInfo) -> Data {
        HazardNoticePDFBuilder().build(info, calendar: fixedCalendar)
    }

    private func document(_ data: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    /// 纯蓝填充图：像素色相可与其他墨迹区分，用于定位照片区域。
    private func makeImage(width: Int = 240, height: Int = 160) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private struct Raster {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let bytesPerRow: Int
    }

    private func rasterize(_ page: CGPDFPage) throws -> Raster {
        let width = Int(HazardNoticePDFBuilder.pageSize.width)
        let height = Int(HazardNoticePDFBuilder.pageSize.height)
        let bytesPerRow = width * 4
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bytesPerRow * height, alignment: 4
        )
        defer { buffer.deallocate() }

        let context = try XCTUnwrap(
            CGContext(
                data: buffer, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.drawPDFPage(page)

        let bytes = UnsafeBufferPointer(
            start: buffer.assumingMemoryBound(to: UInt8.self),
            count: bytesPerRow * height
        )
        return Raster(pixels: Array(bytes), width: width, height: height, bytesPerRow: bytesPerRow)
    }

    /// 矩形内是否存在非白墨迹。
    private func hasInk(_ raster: Raster, in rect: CGRect) -> Bool {
        let minX = max(0, Int(rect.minX))
        let maxX = min(raster.width - 1, Int(rect.maxX))
        let minY = max(0, Int(rect.minY))
        let maxY = min(raster.height - 1, Int(rect.maxY))
        guard minX <= maxX, minY <= maxY else { return false }
        for row in minY...maxY {
            let base = row * raster.bytesPerRow
            for x in minX...maxX {
                let index = base + x * 4
                if raster.pixels[index] < 200
                    || raster.pixels[index + 1] < 200
                    || raster.pixels[index + 2] < 200 {
                    return true
                }
            }
        }
        return false
    }

    /// 矩形内是否存在红色墨迹（联名角标是红字，与黑字可分）。
    private func hasRedInk(_ raster: Raster, in rect: CGRect) -> Bool {
        let minX = max(0, Int(rect.minX))
        let maxX = min(raster.width - 1, Int(rect.maxX))
        let minY = max(0, Int(rect.minY))
        let maxY = min(raster.height - 1, Int(rect.maxY))
        for row in minY...maxY {
            let base = row * raster.bytesPerRow
            for x in minX...maxX {
                let index = base + x * 4
                let r = raster.pixels[index]
                let g = raster.pixels[index + 1]
                let b = raster.pixels[index + 2]
                if r < 230, r > 100, g < 110, b < 110 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - 三联单结构

    /// 三联单 = 每联一页共 3 页，即便字段留空也不许少页。
    func testThreeCounterpartPages() throws {
        let pdf = try document(build(makeInfo(photo: try makeImage())))
        XCTAssertEqual(pdf.numberOfPages, 3, "存根联/被检单位联/复查联各一页")

        let minimal = try document(build(makeInfo(location: nil, advice: nil, deadline: nil, photo: nil, qrPayload: nil)))
        XCTAssertEqual(minimal.numberOfPages, 3, "字段留空页数不变，样表形制不塌")
    }

    /// 每页右上角都有联名角标（红字墨迹落在 counterpartFrame 内）。
    func testCounterpartLabelOnEveryPage() throws {
        let pdf = try document(build(makeInfo()))
        let frame = HazardNoticePDFBuilder.counterpartFrame()
        // PDF 原点在左下、位图首行在顶边，换算成位图行区间。
        let rect = CGRect(
            x: frame.minX,
            y: HazardNoticePDFBuilder.pageSize.height - frame.maxY,
            width: frame.width,
            height: frame.height
        )
        for pageNumber in 1...3 {
            let page = try XCTUnwrap(pdf.page(at: pageNumber))
            let raster = try rasterize(page)
            XCTAssertTrue(
                hasRedInk(raster, in: rect.insetBy(dx: -4, dy: -4)),
                "第 \(pageNumber) 页右上角应有联名角标"
            )
        }
    }

    /// 三联的联名文案（纯函数直接断言，形制固定）。
    func testCounterpartLabels() {
        XCTAssertEqual(HazardNoticeCounterpart.stub.label, "存根联")
        XCTAssertEqual(HazardNoticeCounterpart.inspected.label, "被检单位联")
        XCTAssertEqual(HazardNoticeCounterpart.review.label, "复查联")
        XCTAssertEqual(HazardNoticeCounterpart.allCases.count, 3)
    }

    /// 每页都有页脚（页码 + 联名）与签字栏墨迹。
    func testFooterAndSignatureInkOnEveryPage() throws {
        let pdf = try document(build(makeInfo()))
        let pageSize = HazardNoticePDFBuilder.pageSize
        // 位图行 = pageSize.height - PDF y。
        let footerRect = CGRect(x: 0, y: pageSize.height - 40, width: pageSize.width, height: 40)
        let signatureRect = CGRect(x: 0, y: pageSize.height - 110, width: pageSize.width, height: 60)
        for pageNumber in 1...3 {
            let page = try XCTUnwrap(pdf.page(at: pageNumber))
            let raster = try rasterize(page)
            XCTAssertTrue(hasInk(raster, in: footerRect), "第 \(pageNumber) 页应有页脚页码")
            XCTAssertTrue(hasInk(raster, in: signatureRect), "第 \(pageNumber) 页应有被检人签字栏")
        }
    }

    // MARK: - 照片与二维码

    /// 整改前水印照片三联同图：每联的照片框内都应出现蓝色照片像素。
    func testBeforePhotoOnEveryCounterpartPage() throws {
        let photo = try makeImage()
        let document = try document(build(makeInfo(photo: photo)))
        let frame = HazardNoticePDFBuilder.photoFrame()
        // PDF 原点在左下、位图首行在顶边，换算成位图行区间。
        let top = HazardNoticePDFBuilder.pageSize.height - frame.maxY
        let rect = CGRect(x: frame.minX, y: top, width: frame.width, height: frame.height)

        for pageNumber in 1...3 {
            let page = try XCTUnwrap(document.page(at: pageNumber))
            let raster = try rasterize(page)
            XCTAssertTrue(
                hasBlueInk(raster, in: rect.insetBy(dx: 4, dy: 4)),
                "第 \(pageNumber) 联应带整改前照片"
            )
        }
    }

    /// 照片等比置入：4:1 宽图在 3:2 框内铺满宽度、高度按比例。
    func testPhotoLetterboxed() throws {
        let photo = try makeImage(width: 400, height: 100)
        let data = build(makeInfo(photo: photo))
        let document = try document(data)
        let page = try XCTUnwrap(document.page(at: 1))
        let raster = try rasterize(page)
        let box = try XCTUnwrap(blueBounds(raster), "应有照片像素区")

        let ratio = box.width / box.height
        XCTAssertEqual(ratio, 4.0, accuracy: 0.12, "宽图 4:1 必须等比，实测 \(ratio)")
        let frame = HazardNoticePDFBuilder.photoFrame()
        XCTAssertLessThanOrEqual(box.width, frame.width + 2, "照片不得超出照片框宽")
    }

    /// 防伪二维码：给了载荷就在 qrFrame 画墨迹；nil 则该区空白。
    func testQRCodePresence() throws {
        let pdf = try document(build(makeInfo(qrPayload: "hash-of-original")))
        let qrFrame = HazardNoticePDFBuilder.qrFrame()
        let top = HazardNoticePDFBuilder.pageSize.height - qrFrame.maxY
        let rect = CGRect(x: qrFrame.minX, y: top, width: qrFrame.width, height: qrFrame.height)
        for pageNumber in 1...3 {
            let page = try XCTUnwrap(pdf.page(at: pageNumber))
            let raster = try rasterize(page)
            XCTAssertTrue(hasInk(raster, in: rect.insetBy(dx: 4, dy: 4)), "第 \(pageNumber) 联应带防伪二维码")
        }

        let bare = try document(build(makeInfo(advice: nil, deadline: nil, qrPayload: nil)))
        let barePage = try XCTUnwrap(bare.page(at: 1))
        let bareRaster = try rasterize(barePage)
        XCTAssertFalse(
            hasInk(bareRaster, in: rect.insetBy(dx: 4, dy: 4)),
            "无载荷时二维码区应空白（不画占位框）"
        )
    }

    private func hasBlueInk(_ raster: Raster, in rect: CGRect) -> Bool {
        let minX = max(0, Int(rect.minX))
        let maxX = min(raster.width - 1, Int(rect.maxX))
        let minY = max(0, Int(rect.minY))
        let maxY = min(raster.height - 1, Int(rect.maxY))
        for row in minY...maxY {
            let base = row * raster.bytesPerRow
            for x in minX...maxX {
                let index = base + x * 4
                let b = Int(raster.pixels[index + 2])
                let r = Int(raster.pixels[index])
                if b > 150, b > r + 60 {
                    return true
                }
            }
        }
        return false
    }

    private func blueBounds(_ raster: Raster) -> CGRect? {
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        for row in 0..<raster.height {
            let base = row * raster.bytesPerRow
            for x in 0..<raster.width {
                let index = base + x * 4
                let b = Int(raster.pixels[index + 2])
                let r = Int(raster.pixels[index])
                guard b > 150, b > r + 60 else { continue }
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, row); maxY = max(maxY, row)
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }
        return CGRect(x: CGFloat(minX), y: CGFloat(minY),
                      width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
    }

    // MARK: - 样表字段文案（严格按 roadmap §2.3）

    /// 时限行形制：「限于 2026年12月22日前」；无限期整行不画（空串）。
    func testDeadlineLine() throws {
        var calendar = fixedCalendar
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 22
        let deadline = calendar.date(from: components)!
        XCTAssertEqual(
            HazardNoticePDFBuilder.deadlineLine(for: deadline, calendar: fixedCalendar),
            "限于 2026年12月22日前"
        )
        XCTAssertEqual(HazardNoticePDFBuilder.deadlineLine(for: nil, calendar: fixedCalendar), "", "无限期不画时限行")
    }

    /// 检查日期形制：「2026年12月19日」。
    func testDateText() {
        XCTAssertEqual(
            HazardNoticePDFBuilder.dateText(inspectionDate, calendar: fixedCalendar),
            "2026年12月19日"
        )
    }

    /// 隐患内容行：部位在前、分「｜」相接；无部位只给正文。
    func testContentLine() {
        XCTAssertEqual(
            HazardNoticePDFBuilder.contentLine(location: "2#楼东侧 12 层", content: "临边防护缺失"),
            "2#楼东侧 12 层｜临边防护缺失"
        )
        XCTAssertEqual(
            HazardNoticePDFBuilder.contentLine(location: "  ", content: "配电箱未上锁"),
            "配电箱未上锁",
            "空白部位视同没有"
        )
    }

    /// 「标签：值」行形制（值空也保留标签，样表字段一个不少）。
    func testFieldLine() {
        XCTAssertEqual(HazardNoticePDFBuilder.fieldLine(label: "受检单位", value: "××劳务"), "受检单位：××劳务")
        XCTAssertEqual(HazardNoticePDFBuilder.fieldLine(label: "编号", value: "安字第 261219-01 号"), "编号：安字第 261219-01 号")
    }

    /// 标题固定为「隐患整改通知单」。
    func testTitle() {
        XCTAssertEqual(HazardNoticePDFBuilder.title, "隐患整改通知单")
    }

    /// 长正文排版预算：wrappedHeight 随内容增长（多行不止一行高）。
    func testWrappedHeightGrows() {
        let one = HazardNoticePDFBuilder.wrappedHeight("短句", fontSize: 12, width: 400, minimum: 0)
        let many = HazardNoticePDFBuilder.wrappedHeight(String(repeating: "临边防护栏杆缺失，", count: 30), fontSize: 12, width: 400, minimum: 0)
        XCTAssertGreaterThan(many, one * 2, "长文应折成多行，高度预算必须跟上")
    }

    /// 输出必须是 PDF 字节流。
    func testHeaderBytes() {
        let data = build(makeInfo())
        XCTAssertEqual(String(decoding: data.prefix(5), as: UTF8.self), "%PDF-")
    }
}
