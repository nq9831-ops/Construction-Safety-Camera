import XCTest
import CoreGraphics
@testable import CSCore

final class ExportTests: XCTestCase {

    // MARK: - 夹具

    private func makeCover(photoCount: Int) -> PDFReportBuilder.CoverInfo {
        PDFReportBuilder.CoverInfo(
            projectName: "工地 A",
            dateRange: "2025-01-01 ~ 2025-01-31",
            photographer: "张三",
            photoCount: photoCount
        )
    }

    private func makeEntries(count: Int) -> [ReportEntry] {
        (0..<count).map { index in
            ReportEntry(
                title: "第 \(index + 1) 条：临边防护缺失",
                capturedAt: Date(timeIntervalSince1970: 1_735_689_600 + Double(index) * 3600),
                note: "整改前检查，护栏高度不足",
                image: makeImage()
            )
        }
    }

    private func makeImage(width: Int = 120, height: Int = 80) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private func buildPDF(entries: [ReportEntry]) -> Data {
        PDFReportBuilder().build(cover: makeCover(photoCount: entries.count), entries: entries)
    }

    private func openDocument(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    // MARK: - PDF 结构

    func testPDFHeaderBytes() {
        let data = buildPDF(entries: makeEntries(count: 2))
        let header = String(decoding: data.prefix(5), as: UTF8.self)
        XCTAssertEqual(header, "%PDF-", "输出必须是 PDF 字节流")
    }

    func testPageCountEqualsEntryCountPlusCover() throws {
        let entries = makeEntries(count: 3)
        let data = buildPDF(entries: entries)
        let document = try XCTUnwrap(openDocument(data), "应能从数据构造 CGPDFDocument")
        XCTAssertEqual(document.numberOfPages, entries.count + 1, "封面 1 页 + 每条一页")
    }

    func testEmptyEntriesStillHasSinglePage() throws {
        let data = buildPDF(entries: [])
        let document = try XCTUnwrap(openDocument(data), "空条目也应产出可解析 PDF")
        XCTAssertEqual(document.numberOfPages, 1, "无条目时只保留封面一页")
    }

    func testEveryPageHasNonEmptyMediaBox() throws {
        let entries = makeEntries(count: 2)
        let data = buildPDF(entries: entries)
        let document = try XCTUnwrap(openDocument(data))

        XCTAssertGreaterThan(document.numberOfPages, 0)
        for pageIndex in 1...document.numberOfPages {
            let page = try XCTUnwrap(document.page(at: pageIndex), "第 \(pageIndex) 页应可读取")
            let box = page.getBoxRect(.mediaBox)
            XCTAssertGreaterThan(box.width, 0, "第 \(pageIndex) 页 mediaBox 宽度")
            XCTAssertGreaterThan(box.height, 0, "第 \(pageIndex) 页 mediaBox 高度")
            XCTAssertEqual(box.width, PDFReportBuilder.pageSize.width, accuracy: 0.5)
            XCTAssertEqual(box.height, PDFReportBuilder.pageSize.height, accuracy: 0.5)
        }
    }

    // MARK: - 地图链接

    func testMapLinkBuildsURLForValidCoordinates() throws {
        let url = try XCTUnwrap(MapLink.url(lat: 31.23, lng: 121.47, label: "2#楼东侧 开挖"))
        XCTAssertEqual(url.scheme, "maps")
        let absolute = url.absoluteString
        XCTAssertTrue(absolute.contains("ll=31.23,121.47"), "query 应含 ll 坐标，实际：\(absolute)")
        XCTAssertTrue(absolute.contains("q="), "query 应含 q 标签，实际：\(absolute)")
        XCTAssertTrue(absolute.contains("%23"), "# 应被 urlQueryAllowed 编码，实际：\(absolute)")
        XCTAssertFalse(absolute.contains(" "), "空格应被编码，实际：\(absolute)")
    }

    func testMapLinkRejectsOutOfRangeAndNonFinite() {
        XCTAssertNil(MapLink.url(lat: 95, lng: 121.47, label: "越界纬度"))
        XCTAssertNil(MapLink.url(lat: 31.23, lng: 200, label: "越界经度"))
        XCTAssertNil(MapLink.url(lat: .nan, lng: 121.47, label: "NaN 纬度"))
        XCTAssertNil(MapLink.url(lat: .infinity, lng: 121.47, label: "无穷纬度"))
    }
}
