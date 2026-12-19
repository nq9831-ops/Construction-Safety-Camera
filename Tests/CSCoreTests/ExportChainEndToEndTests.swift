import CoreGraphics
import PDFKit
import SwiftData
import XCTest
@testable import CSCore

/// 导出链路端到端（关键路径自动化）：
/// 项目包 PDF（封面 + 逐条页）与隐患整改通知单三联单 PDF 的生成成功、非空、
/// 关键文本/页面结构/落盘重开。不依赖相机/真机/网络。
final class ExportChainEndToEndTests: XCTestCase {

    // MARK: - 夹具

    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 10) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        return fixedCalendar.date(from: components)!
    }

    /// 纯蓝填充图，与黑色文字像素可区分。
    private func makeImage(width: Int = 240, height: Int = 160) throws -> CGImage {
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

    private func openDocument(_ data: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    /// 用 PDFKit 抽取全部页面文本（按页拼接），供关键字段断言。
    private func pdfText(_ data: Data) throws -> String {
        let document = try XCTUnwrap(PDFDocument(data: data), "PDFKit 应能解析生成的 PDF")
        return try (0..<document.pageCount).map { index in
            try XCTUnwrap(document.page(at: index)?.string, "第 \(index + 1) 页应可抽取文本")
        }.joined(separator: "\n")
    }

    /// 去除全部空白：PDFKit 对中文全角标点后常插入空格（如「条： 临边」），
    /// 关键文本断言先归一化空白再比对，避免被抽取器排版差异误伤。
    private func compact(_ string: String) -> String {
        string.filter { !$0.isWhitespace }
    }

    private func buildReport(entries: [ReportEntry]) -> Data {
        PDFReportBuilder().build(
            cover: .init(
                projectName: "厦沙高速",
                dateRange: "2026-12-19 ~ 2026-12-21",
                photographer: "王工",
                photoCount: entries.count
            ),
            entries: entries
        )
    }

    private func makeEntries(image: CGImage, count: Int) -> [ReportEntry] {
        (0..<count).map { index in
            ReportEntry(
                title: "第 \(index + 1) 条：临边防护栏杆缺失",
                capturedAt: date(2026, 12, 19, hour: 10 + index),
                note: "整改前检查，护栏高度不足",
                image: image
            )
        }
    }

    /// 用真实 `HazardFlow.issue` 建一条隐患，再按 App 层同口径装配通知单内容。
    @MainActor
    private func makeIssuedHazard(
        in context: ModelContext
    ) throws -> (hazard: Hazard, project: Project, before: Capture, subcontractor: Subcontractor) {
        let project = Project(
            name: "厦沙高速",
            fullTitle: "厦沙高速A标段项目部",
            noticePrefix: "安字第",
            departmentName: "安质部",
            parentCompanyTitle: "中铁十二局集团第×工程有限公司"
        )
        context.insert(project)
        let subcontractor = Subcontractor(
            name: "××劳务分包有限公司", managerName: "赵队长", workerCount: 120, project: project
        )
        context.insert(subcontractor)
        let before = Capture(
            projectId: project.id,
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: project.name,
            siteNameSnapshot: "2#楼",
            capturedAt: date(2026, 12, 19, hour: 9),
            lat: 24.79,
            lng: 118.08
        )
        context.insert(before)

        let issuedAt = date(2026, 12, 19, hour: 10)
        let deadline = HazardFlow.defaultDeadline(from: issuedAt, calendar: fixedCalendar)
        let hazard = try HazardFlow.issue(
            for: before,
            subcontractor: subcontractor,
            content: "临边防护栏杆缺失",
            location: "2#楼东侧 12 层临边",
            rectificationAdvice: "按 JGJ59-2011 补齐临边防护栏杆并挂警示牌",
            deadline: deadline,
            issuedBy: "王工",
            now: issuedAt,
            calendar: fixedCalendar,
            in: context
        )
        try context.save()
        return (hazard, project, before, subcontractor)
    }

    /// 与 `HazardDetailView.noticeInfo` 同口径的装配（CSCore 测试不依赖 App 层）。
    private func makeNoticeInfo(
        hazard: Hazard,
        project: Project,
        photo: CGImage?,
        qrPayload: String?
    ) -> HazardNoticeInfo {
        var headerLines: [String] = []
        if let parent = project.parentCompanyTitle, !parent.isEmpty {
            headerLines.append(parent)
        }
        let fullTitle = project.fullTitle ?? project.name
        headerLines.append(fullTitle)
        var inspectingUnit = fullTitle
        if !project.departmentName.isEmpty {
            inspectingUnit += " \(project.departmentName)"
        }
        return HazardNoticeInfo(
            number: hazard.number,
            inspectedUnit: hazard.subcontractor?.name ?? "未指派单位",
            inspectingUnit: inspectingUnit,
            inspectionDate: hazard.createdAt,
            location: hazard.location,
            content: hazard.content,
            rectificationAdvice: hazard.rectificationAdvice,
            deadline: hazard.deadline,
            issuedBy: hazard.issuedBy ?? "未署名",
            headerLines: headerLines,
            beforePhoto: photo,
            qrPayload: qrPayload
        )
    }

    // MARK: - 项目包 PDF

    /// 项目包 PDF：非空、可解析、A4 页幅、页数 = 封面 1 + 条目数（含无图视频条目）。
    func testProjectPackagePDFStructureAndPages() throws {
        let image = try makeImage()
        var entries = makeEntries(image: image, count: 2)
        entries.append(
            ReportEntry(
                title: "吊篮未验收（隐患记录）",
                capturedAt: date(2026, 12, 21, hour: 9),
                note: "现场复查",
                image: nil,
                mediaLabel: "视频 · 00:12"
            )
        )
        let data = buildReport(entries: entries)
        XCTAssertGreaterThan(data.count, 1_000, "PDF 应有实质内容")
        XCTAssertEqual(String(decoding: data.prefix(5), as: UTF8.self), "%PDF-")

        let document = try openDocument(data)
        XCTAssertEqual(document.numberOfPages, 4, "封面 + 3 条记录")
        for pageIndex in 1...document.numberOfPages {
            let page = try XCTUnwrap(document.page(at: pageIndex))
            let box = page.getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, PDFReportBuilder.pageSize.width, accuracy: 0.5)
            XCTAssertEqual(box.height, PDFReportBuilder.pageSize.height, accuracy: 0.5)
        }
    }

    /// 项目包 PDF 关键文本：封面工程名/日期范围/拍摄人/总数、条目标题/备注/页码。
    func testProjectPackagePDFContainsKeyTexts() throws {
        let image = try makeImage()
        var entries = makeEntries(image: image, count: 2)
        entries.append(
            ReportEntry(
                title: "吊篮未验收（隐患记录）",
                capturedAt: date(2026, 12, 21, hour: 9),
                note: "现场复查",
                image: nil,
                mediaLabel: "视频 · 00:12"
            )
        )
        let text = compact(try pdfText(buildReport(entries: entries)))

        XCTAssertTrue(text.contains(compact("厦沙高速")), "封面应含工程名")
        XCTAssertTrue(text.contains(compact("2026-12-19 ~ 2026-12-21")), "封面应含日期范围")
        XCTAssertTrue(text.contains(compact("王工")), "封面应含拍摄人")
        XCTAssertTrue(text.contains(compact("第 1 / 4 页")), "页脚页码计入封面")
        XCTAssertTrue(text.contains(compact("第 4 / 4 页")), "末页页码等于总页数")
        XCTAssertTrue(text.contains(compact("第 1 条：临边防护栏杆缺失")), "条目标题应存在")
        XCTAssertTrue(text.contains(compact("整改前检查，护栏高度不足")), "条目备注应存在")
        XCTAssertTrue(text.contains(compact("吊篮未验收（隐患记录）")), "无图视频条目不得静默丢")
        XCTAssertTrue(text.contains(compact("视频 · 00:12")), "视频媒体标注应存在")
    }

    /// 空条目仍出 1 页封面；大批量条目页数与内容随条目线性增长。
    func testProjectPackagePDFEmptyAndBulk() throws {
        let empty = buildReport(entries: [])
        XCTAssertGreaterThan(empty.count, 200)
        XCTAssertEqual(try openDocument(empty).numberOfPages, 1, "空条目只出封面")
        let emptyText = compact(try pdfText(empty))
        XCTAssertTrue(emptyText.contains(compact("厦沙高速")))
        XCTAssertTrue(emptyText.contains(compact("第 1 / 1 页")))

        let image = try makeImage(width: 80, height: 60)
        let bulk = buildReport(entries: makeEntries(image: image, count: 20))
        XCTAssertGreaterThan(bulk.count, 20_000, "20 条记录的 PDF 应有足够体积")
        XCTAssertEqual(try openDocument(bulk).numberOfPages, 21, "封面 + 20 条")
        let bulkText = compact(try pdfText(bulk))
        XCTAssertTrue(bulkText.contains(compact("第 20 条：临边防护栏杆缺失")), "批量末条标题应存在")
        XCTAssertTrue(bulkText.contains(compact("第 21 / 21 页")))
    }

    // MARK: - 隐患整改通知单三联单 PDF

    /// 真实建单 → 通知单三联单：3 页、非空、A4 页幅、每页联名与关键字段齐全。
    @MainActor
    func testHazardNoticePDFFromIssuedHazardHasThreePagesAndAllFields() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let issued = try makeIssuedHazard(in: context)
        let photo = try makeImage()
        let qrPayload = String(repeating: "a", count: 64)
        let info = makeNoticeInfo(hazard: issued.hazard, project: issued.project, photo: photo, qrPayload: qrPayload)
        let data = HazardNoticePDFBuilder().build(info, calendar: fixedCalendar)

        XCTAssertGreaterThan(data.count, 10_000, "含照片与二维码的三联单应有实质体积")
        XCTAssertEqual(String(decoding: data.prefix(5), as: UTF8.self), "%PDF-")

        let document = try openDocument(data)
        XCTAssertEqual(document.numberOfPages, 3, "存根联 / 被检单位联 / 复查联各一页")
        for pageIndex in 1...3 {
            let page = try XCTUnwrap(document.page(at: pageIndex))
            let box = page.getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, HazardNoticePDFBuilder.pageSize.width, accuracy: 0.5)
            XCTAssertEqual(box.height, HazardNoticePDFBuilder.pageSize.height, accuracy: 0.5)
        }

        let text = try pdfText(data)
        XCTAssertTrue(text.contains("隐患整改通知单"), "标题固定")
        XCTAssertTrue(text.contains("安字第 261219-01 号"), "编号应印在通知单上")
        XCTAssertTrue(text.contains("××劳务分包有限公司"), "受检单位应印在通知单上")
        XCTAssertTrue(text.contains("中铁十二局集团第×工程有限公司"), "子公司抬头应存在")
        XCTAssertTrue(text.contains("厦沙高速A标段项目部"), "项目部全称应存在")
        XCTAssertTrue(text.contains("安质部"), "检查单位含部门名")
        XCTAssertTrue(text.contains("2026年12月19日"), "检查日期形制")
        XCTAssertTrue(text.contains("2#楼东侧 12 层临边"), "部位应存在")
        XCTAssertTrue(text.contains("临边防护栏杆缺失"), "隐患内容应存在")
        XCTAssertTrue(text.contains("补齐临边防护栏杆并挂警示牌"), "整改建议应存在")
        XCTAssertTrue(text.contains("限于 2026年12月21日前"), "默认 3 天时限应存在")
        XCTAssertTrue(text.contains("王工"), "签发人应存在")

        // 三联各一页，逐页核对联名角标。
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let labels = HazardNoticeCounterpart.allCases.map(\.label)
        for (index, label) in labels.enumerated() {
            let pageText = try XCTUnwrap(pdf.page(at: index)?.string)
            XCTAssertTrue(pageText.contains(label), "第 \(index + 1) 页应为 \(label)")
        }
    }

    /// 字段留空仍保持三联 3 页；无限期不画时限行；无照片时体积明显更小。
    @MainActor
    func testHazardNoticePDFMinimalFieldsAndNoDeadline() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let issued = try makeIssuedHazard(in: context)

        // 构造最小内容：无部位/无建议/无限期/无照片/无二维码。
        let minimal = HazardNoticeInfo(
            number: issued.hazard.number,
            inspectedUnit: "未指派单位",
            inspectingUnit: "厦沙高速A标段项目部 安质部",
            inspectionDate: issued.hazard.createdAt,
            location: nil,
            content: issued.hazard.content,
            rectificationAdvice: nil,
            deadline: nil,
            issuedBy: "未署名"
        )
        let minimalData = HazardNoticePDFBuilder().build(minimal, calendar: fixedCalendar)
        let minimalDocument = try openDocument(minimalData)
        XCTAssertEqual(minimalDocument.numberOfPages, 3, "字段留空页数不变")

        let minimalText = try pdfText(minimalData)
        XCTAssertTrue(minimalText.contains("隐患整改通知单"))
        XCTAssertTrue(minimalText.contains("安字第 261219-01 号"))
        XCTAssertTrue(minimalText.contains("临边防护栏杆缺失"))
        XCTAssertFalse(minimalText.contains("限于 "), "无限期整行不画")
        XCTAssertFalse(minimalText.contains("2026年12月21日"), "无限期不出现时限日期")

        // 带照片与二维码的版本应明显更大（照片/二维码确实被编码进 PDF）。
        let richInfo = makeNoticeInfo(
            hazard: issued.hazard,
            project: issued.project,
            photo: try makeImage(),
            qrPayload: String(repeating: "b", count: 64)
        )
        let richData = HazardNoticePDFBuilder().build(richInfo, calendar: fixedCalendar)
        XCTAssertGreaterThan(richData.count, minimalData.count + 2_000, "照片与二维码应进入 PDF 字节流")
    }

    /// 通知单落盘到临时目录后重新打开：字节一致、3 页、可抽取关键文本。
    @MainActor
    func testHazardNoticePDFWrittenToTempFileReopens() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let issued = try makeIssuedHazard(in: context)
        let info = makeNoticeInfo(
            hazard: issued.hazard,
            project: issued.project,
            photo: try makeImage(),
            qrPayload: String(repeating: "c", count: 64)
        )
        let data = HazardNoticePDFBuilder().build(info, calendar: fixedCalendar)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoticeExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileName = "整改通知单_\(issued.hazard.number.replacingOccurrences(of: " ", with: "")).pdf"
        let fileURL = directory.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: .atomic)

        let readBack = try Data(contentsOf: fileURL)
        XCTAssertEqual(readBack, data, "落盘字节应与生成结果一致")
        XCTAssertEqual(fileName, "整改通知单_安字第261219-01号.pdf", "文件名形制与 App 层一致")

        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        XCTAssertEqual(document.pageCount, 3)
        let text = try XCTUnwrap(document.string)
        XCTAssertTrue(text.contains("安字第 261219-01 号"))
        XCTAssertTrue(text.contains("限于 2026年12月21日前"))
    }
}
