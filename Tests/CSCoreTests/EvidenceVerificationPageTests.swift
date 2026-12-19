import CoreGraphics
import Foundation
import SwiftData
import XCTest
@testable import CSCore

/// 校验说明页（自包含 HTML）与 PDF 封面链信息测试。
@MainActor
final class EvidenceVerificationPageTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var rootURL: URL!
    private var store: FileStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = container.mainContext
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("evidence-page-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        store = FileStore(rootURL: rootURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
        container = nil
        context = nil
        store = nil
        try super.tearDownWithError()
    }

    // MARK: - 夹具

    @discardableResult
    private func insertCapture(id: String, plaintext: String, capturedAt: Date) throws -> String {
        let hash = EvidenceChainHasher.sha256Hex(Data(plaintext.utf8))
        let capture = Capture(
            id: id,
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "检查项-\(id)",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "基坑",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08
        )
        let photo = Photo(
            id: "photo-\(id)",
            role: .cover,
            originalPath: "Photos/original/\(id).enc",
            watermarkedPath: "",
            originalHash: hash
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture
        try context.save()
        return hash
    }

    private func makeState() throws -> (state: EvidenceChainState, hashA: String, hashC: String) {
        let hashA = try insertCapture(
            id: "cap-a", plaintext: "legacy-a",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        let service = EvidenceChainService(store: store)
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        let hashC = try insertCapture(
            id: "cap-c", plaintext: "new-c",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_200)
        )
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))
        return (state, hashA, hashC)
    }

    // MARK: - 校验说明页 HTML

    func testHTMLContainsSummaryFormulaAndLedger() throws {
        let fixture = try makeState()
        let rows = EvidenceVerificationPageBuilder.rows(
            state: fixture.state,
            captures: try context.fetch(FetchDescriptor<Capture>())
        )
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].segment, .legacy)
        XCTAssertEqual(rows[0].sequence, 1)
        XCTAssertNil(rows[0].chainHash)
        XCTAssertEqual(rows[1].segment, .incremental)
        XCTAssertEqual(rows[1].sequence, 1)
        XCTAssertEqual(rows[1].chainHash, fixture.state.head)

        let html = EvidenceVerificationPageBuilder.buildHTML(
            state: fixture.state,
            rows: rows,
            options: .init(
                maxRows: 500,
                generatedAt: Date(timeIntervalSince1970: 1_760_000_400),
                appVersion: "0.1.0 (1)"
            )
        )
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(html.contains("证据链校验说明"))
        XCTAssertTrue(html.contains("SHA-256"))
        XCTAssertTrue(html.contains("H(n) = SHA-256( ASCII(mediaHash_n) || ASCII(H(n-1)) )"))
        XCTAssertTrue(html.contains(fixture.state.anchor), "应包含存量锚点")
        XCTAssertTrue(html.contains(fixture.state.head), "应包含链头")
        XCTAssertTrue(html.contains(fixture.hashA), "应包含存量段媒体哈希")
        XCTAssertTrue(html.contains(fixture.hashC), "应包含增量段媒体哈希")
        XCTAssertTrue(html.contains("cap-a"))
        XCTAssertTrue(html.contains("cap-c"))
        XCTAssertTrue(html.contains("复算方法"))
        XCTAssertTrue(html.contains("sha256_hex"))
        XCTAssertTrue(html.contains("存量锚点段"))
        XCTAssertTrue(html.contains("增量链段"))
        XCTAssertTrue(html.contains("manifest.json"))
        XCTAssertTrue(html.contains("evidenceChain"))
        XCTAssertTrue(html.contains("检查项-cap-c"))
        XCTAssertTrue(html.contains("2025-10-09T"), "应给出 UTC 拍摄时间")
        XCTAssertTrue(html.contains("@media print"), "应带打印样式")
        XCTAssertFalse(html.contains("ledger-truncated"), "未超限不应出现截断提示")
        // 自包含：不得引用任何外部资源。
        XCTAssertFalse(html.contains("http://"))
        XCTAssertFalse(html.contains("https://"))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<link"))
    }

    func testHTMLEscapesUntrustedText() throws {
        let records = [
            EvidenceChainAnchorRecord(
                captureId: "cap-<script>alert(1)</script>&\"'",
                mediaHash: String(repeating: "a", count: 64)
            ),
        ]
        let state = EvidenceChainState(
            anchor: EvidenceChainHasher.anchorDigest(records: records),
            anchorRecords: records,
            entries: [],
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        let rows = [
            EvidenceVerificationRow(
                segment: .legacy,
                sequence: 1,
                captureId: records[0].captureId,
                itemName: "<b>名称</b>",
                mediaHash: records[0].mediaHash
            ),
        ]
        let html = EvidenceVerificationPageBuilder.buildHTML(state: state, rows: rows)
        XCTAssertFalse(html.contains("<script>alert(1)</script>"), "原始标签必须被转义")
        XCTAssertTrue(html.contains("cap-&lt;script&gt;alert(1)&lt;/script&gt;&amp;&quot;&#39;"))
        XCTAssertTrue(html.contains("&lt;b&gt;名称&lt;/b&gt;"))
    }

    func testHTMLLargeLibraryTruncatesRows() throws {
        let records = (0..<10).map { index in
            EvidenceChainAnchorRecord(
                captureId: String(format: "cap-%02d", index),
                mediaHash: EvidenceChainHasher.sha256Hex(Data("m\(index)".utf8))
            )
        }
        let state = EvidenceChainState(
            anchor: EvidenceChainHasher.anchorDigest(records: records),
            anchorRecords: records,
            entries: [],
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        let rows = EvidenceVerificationPageBuilder.rows(state: state, captures: [])
        let html = EvidenceVerificationPageBuilder.buildHTML(
            state: state,
            rows: rows,
            options: .init(maxRows: 3, generatedAt: Date(timeIntervalSince1970: 1_760_000_400))
        )
        XCTAssertTrue(html.contains("ledger-truncated"), "超限应给出截断说明")
        XCTAssertTrue(html.contains("共 10 条记录，本页仅列出前 3 条"))
        XCTAssertEqual(html.components(separatedBy: "data-segment=").count - 1, 3, "只渲染前 3 行")
        XCTAssertFalse(html.contains("data-capture-id=\"cap-09\""))
        XCTAssertTrue(html.contains("cap-00") && html.contains("cap-02"))
    }

    func testHTMLWithoutRowsFallsBackToStateDetails() throws {
        let fixture = try makeState()
        let html = EvidenceVerificationPageBuilder.buildHTML(state: fixture.state)
        XCTAssertTrue(html.contains(fixture.state.anchor))
        XCTAssertTrue(html.contains(fixture.state.head))
        XCTAssertTrue(html.contains("cap-a"))
        XCTAssertTrue(html.contains("cap-c"))
    }

    // MARK: - PDF 封面链头与锚点

    private let pageSize = PDFReportBuilder.pageSize

    private func rasterizeCover(_ data: Data) throws -> (pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int) {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(document.page(at: 1))
        let width = Int(pageSize.width)
        let height = Int(pageSize.height)
        let bytesPerRow = width * 4
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * height, alignment: 4)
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
        return (Array(bytes), width, height, bytesPerRow)
    }

    private func hasInk(_ raster: (pixels: [UInt8], width: Int, height: Int, bytesPerRow: Int), rows: Range<Int>) -> Bool {
        for row in rows.clamped(to: 0..<raster.height) {
            let base = row * raster.bytesPerRow
            for x in 0..<raster.width {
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

    func testCoverEvidenceLinesFormatting() {
        let head = String(repeating: "a", count: 64)
        let anchor = String(repeating: "b", count: 64)
        XCTAssertEqual(
            PDFReportBuilder.coverEvidenceLines(chainHead: head, chainAnchor: anchor),
            ["证据链头：\(head)", "存量锚点：\(anchor)"]
        )
        XCTAssertEqual(
            PDFReportBuilder.coverEvidenceLines(chainHead: head, chainAnchor: nil),
            ["证据链头：\(head)"]
        )
        XCTAssertTrue(PDFReportBuilder.coverEvidenceLines(chainHead: nil, chainAnchor: nil).isEmpty)
        XCTAssertTrue(PDFReportBuilder.coverEvidenceLines(chainHead: "", chainAnchor: "").isEmpty)
    }

    func testPDFCoverDrawsChainHeadAndAnchorWithoutChangingPageCount() throws {
        let head = String(repeating: "3", count: 64)
        let anchor = String(repeating: "7", count: 64)
        let baseCover = PDFReportBuilder.CoverInfo(
            projectName: "工地 A",
            dateRange: "2026-12-19",
            photographer: "张三",
            photoCount: 1
        )
        let chainedCover = PDFReportBuilder.CoverInfo(
            projectName: "工地 A",
            dateRange: "2026-12-19",
            photographer: "张三",
            photoCount: 1,
            chainHead: head,
            chainAnchor: anchor
        )
        let baseData = PDFReportBuilder().build(cover: baseCover, entries: [])
        let chainedData = PDFReportBuilder().build(cover: chainedCover, entries: [])
        XCTAssertFalse(baseData.isEmpty)
        XCTAssertFalse(chainedData.isEmpty)

        let base = try rasterizeCover(baseData)
        let chained = try rasterizeCover(chainedData)
        // 链信息行绘制在三行基础信息之下（页面 y≈526–560 → 位图行约 282–316）。
        let chainBand = 276..<320
        XCTAssertFalse(hasInk(base, rows: chainBand), "旧封面（无链信息）该区域应留白")
        XCTAssertTrue(hasInk(chained, rows: chainBand), "新封面应在基础信息下方绘出链头与锚点")

        // 页数不变：封面仍是唯一一页。
        let provider = try XCTUnwrap(CGDataProvider(data: chainedData as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, 1)
    }
}
