import XCTest
import CoreGraphics
@testable import CSCore

/// 逐条成页 PDF 项目包的版面契约：页脚页码、等比置图、空条目仍出封面。
final class PDFReportTests: XCTestCase {

    // MARK: - 夹具

    private let pageSize = PDFReportBuilder.pageSize

    private func makeCover(photoCount: Int) -> PDFReportBuilder.CoverInfo {
        PDFReportBuilder.CoverInfo(
            projectName: "工地 A",
            dateRange: "2025-01-01 ~ 2025-01-31",
            photographer: "张三",
            photoCount: photoCount
        )
    }

    /// 纯蓝填充图，与黑色文字像素可区分，便于在渲染结果里定位图片区域。
    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func build(_ entries: [ReportEntry]) -> Data {
        PDFReportBuilder().build(cover: makeCover(photoCount: entries.count), entries: entries)
    }

    private func document(_ data: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    private struct Raster {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let bytesPerRow: Int
    }

    /// 把一页按 A4 分辨率渲染成 RGBA 位图。
    /// 注意：CGBitmapContext 的缓冲首行对应页面**顶边**（y 最大），故页脚落在末尾几行。
    private func rasterize(_ page: CGPDFPage) throws -> Raster {
        let width = Int(pageSize.width)
        let height = Int(pageSize.height)
        let bytesPerRow = width * 4
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bytesPerRow * height,
            alignment: 4
        )
        defer { buffer.deallocate() }

        let context = try XCTUnwrap(
            CGContext(
                data: buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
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
        return Raster(
            pixels: Array(bytes),
            width: width,
            height: height,
            bytesPerRow: bytesPerRow
        )
    }

    /// 指定像素行区间内是否存在非白像素（文字/图形墨迹）。
    private func hasInk(_ raster: Raster, rows: Range<Int>) -> Bool {
        for row in rows.clamped(to: 0..<raster.height) {
            let base = row * raster.bytesPerRow
            for x in stride(from: 0, to: raster.width, by: 1) {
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

    /// 蓝色系像素的包围盒（像素坐标，行 0 = 页面顶边，故 maxY 才是靠近页脚的一侧）。
    private func imageBounds(_ raster: Raster) -> CGRect? {
        var minX = Int.max
        var maxX = Int.min
        var minY = Int.max
        var maxY = Int.min

        for row in 0..<raster.height {
            let base = row * raster.bytesPerRow
            for x in 0..<raster.width {
                let index = base + x * 4
                let r = Int(raster.pixels[index])
                let b = Int(raster.pixels[index + 2])
                guard b > r + 40, b > 80 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, row)
                maxY = max(maxY, row)
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }
        return CGRect(
            x: CGFloat(minX),
            y: CGFloat(minY),
            width: CGFloat(maxX - minX + 1),
            height: CGFloat(maxY - minY + 1)
        )
    }

    // MARK: - 页脚页码

    func testFooterLabelCountsCoverAsFirstPage() {
        XCTAssertEqual(
            PDFReportBuilder.footerLabel(pageNumber: 1, totalPages: 1),
            "第 1 / 1 页",
            "空条目时封面即唯一一页"
        )
        XCTAssertEqual(
            PDFReportBuilder.footerLabel(pageNumber: 1, totalPages: 4),
            "第 1 / 4 页",
            "封面计入页码"
        )
        XCTAssertEqual(
            PDFReportBuilder.footerLabel(pageNumber: 4, totalPages: 4),
            "第 4 / 4 页",
            "末页页码等于总页数"
        )
    }

    func testEveryPageCarriesFooterInk() throws {
        let image = try makeImage(width: 120, height: 80)
        let entries = (0..<2).map { index in
            ReportEntry(
                title: "第 \(index + 1) 条：临边防护缺失",
                capturedAt: Date(timeIntervalSince1970: 1_735_689_600 + Double(index) * 3600),
                note: "整改前检查",
                image: image
            )
        }
        let document = try document(build(entries))
        XCTAssertEqual(document.numberOfPages, entries.count + 1)

        for pageNumber in 1...document.numberOfPages {
            let page = try XCTUnwrap(document.page(at: pageNumber))
            let raster = try rasterize(page)
            XCTAssertTrue(
                hasInk(raster, rows: (raster.height - 40)..<raster.height),
                "第 \(pageNumber) 页页脚区应有页码墨迹"
            )
        }
    }

    func testEmptyEntriesStillProducesOneCoverPageWithFooter() throws {
        let document = try document(build([]))
        XCTAssertEqual(document.numberOfPages, 1, "0 条时仍输出一页封面")
        let page = try XCTUnwrap(document.page(at: 1))
        let raster = try rasterize(page)
        XCTAssertTrue(
            hasInk(raster, rows: (raster.height - 40)..<raster.height),
            "封面也带页脚页码"
        )
        XCTAssertTrue(
            hasInk(raster, rows: 0..<160),
            "封面顶部应有工程名等文字"
        )
    }

    // MARK: - 等比置图

    /// 视频条目：没有水印图，但有媒体标注。
    ///
    /// 这条守着「静默丢条目」这个缺陷：视频的 `watermarkedPath` 是空的，
    /// 若报告按「有图才成页」处理，一次含视频的导出会凭空少一条记录。
    func testVideoEntryWithoutImageStillProducesPage() throws {
        let data = PDFReportBuilder().build(
            cover: .init(projectName: "工地A", dateRange: "2026-12-14", photographer: "张三", photoCount: 1),
            entries: [
                ReportEntry(
                    title: "吊篮未验收（隐患记录）",
                    capturedAt: Date(),
                    note: nil,
                    image: nil,
                    mediaLabel: "视频 · 00:12"
                )
            ]
        )
        let doc = try document(data)
        XCTAssertEqual(doc.numberOfPages, 2, "封面 + 一条无图视频记录，页数不能少")
    }

    func testWideImageIsPlacedWithoutDistortion() throws {
        let image = try makeImage(width: 300, height: 100)
        let data = build([
            ReportEntry(title: "宽图", capturedAt: Date(), note: nil, image: image),
        ])
        let document = try document(data)
        let page = try XCTUnwrap(document.page(at: 2))
        let raster = try rasterize(page)
        let box = try XCTUnwrap(imageBounds(raster), "条目页应含图片像素区")

        let ratio = box.width / box.height
        XCTAssertEqual(ratio, 3.0, accuracy: 0.15, "宽图 3:1 必须等比，实测 \(ratio)")
        XCTAssertEqual(box.width, pageSize.width - 96, accuracy: 2, "宽图应铺满内容宽度")
        XCTAssertGreaterThanOrEqual(box.minX, 46, "图片不得越过左边距")
        XCTAssertLessThanOrEqual(box.maxX, pageSize.width - 46, "图片不得越过右边距")
        XCTAssertLessThanOrEqual(box.maxY, pageSize.height - 40, "图片不得压到页脚区")
    }

    func testTallImageIsPlacedWithoutDistortion() throws {
        let image = try makeImage(width: 100, height: 400)
        let data = build([
            ReportEntry(title: "高图", capturedAt: Date(), note: nil, image: image),
        ])
        let document = try document(data)
        let page = try XCTUnwrap(document.page(at: 2))
        let raster = try rasterize(page)
        let box = try XCTUnwrap(imageBounds(raster), "条目页应含图片像素区")

        let ratio = box.width / box.height
        XCTAssertEqual(ratio, 0.25, accuracy: 0.02, "高图 1:4 必须等比，实测 \(ratio)")
        XCTAssertLessThanOrEqual(box.maxX, pageSize.width - 46, "图片不得越过右边距")
        XCTAssertGreaterThanOrEqual(box.minX, 46, "图片不得越过左边距")
        XCTAssertLessThanOrEqual(box.maxY, pageSize.height - 40, "图片不得压到页脚区")
        XCTAssertGreaterThanOrEqual(box.minY, 46, "图片不得越过上边距")
    }
}
