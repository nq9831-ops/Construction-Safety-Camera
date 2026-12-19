import CSCore
import Foundation
@testable import MacStationCore
import XCTest

/// 快照扩展字段桥（分包商/隐患关联）的宽容解码与查询层接通。
///
/// 现状：`LibraryPayload` 还是 v1 形态，包里没有这些字段——
/// 桥按「缺失即空」处理；这里同时用**模拟的未来 JSON** 验证
/// 拍摄端补字段后管理台能直接点亮，不需要改代码。
final class ExtendedSnapshotTests: XCTestCase {

    // MARK: 现状：v1 快照没有扩展字段 → 空视图

    func testV1PayloadPlainYieldsEmptyView() throws {
        let payload = TestPackageFactory.makePayload()
        let plain = try payload.encoded()
        let view = ExtendedSnapshot.decode(fromPlain: plain)
        XCTAssertTrue(view.isEmpty)
        XCTAssertTrue(view.subcontractorNames.isEmpty)
        XCTAssertTrue(view.hazardsByCapture.isEmpty)
    }

    func testGarbagePlainYieldsEmptyView() {
        let view = ExtendedSnapshot.decode(fromPlain: Data("not-json".utf8))
        XCTAssertTrue(view.isEmpty)
        let view2 = ExtendedSnapshot.decode(fromPlain: Data())
        XCTAssertTrue(view2.isEmpty)
    }

    // MARK: 未来形态：拍摄端以 v1 追加可选字段 → 自动点亮

    /// 模拟拍摄端在 v1 JSON 上追加 subcontractors/hazards/captures.subcontractorID。
    func testExtendedJSONLightsUpView() throws {
        let payload = TestPackageFactory.makePayload()
        let plainData = try payload.encoded()
        var object = try JSONSerialization.jsonObject(with: plainData) as! [String: Any]
        object["subcontractors"] = [
            ["id": "sc-1", "name": "华鑫劳务", "statusRaw": "on_record"],
            ["id": "sc-2", "name": "恒基模架", "statusRaw": "discharged"],
        ]
        object["hazards"] = [
            [
                "id": "h-1",
                "number": "安字第 261219-01 号",
                "statusRaw": "open",
                "beforeCaptureIds": ["c-2"],
            ],
            [
                "id": "h-2",
                "number": "安字第 261219-02 号",
                "statusRaw": "closed",
                // 候选键写法（关系名直译）也应被识别。
                "afterCaptures": ["c-3"],
            ],
        ]
        // 记录的责任单位。
        var captures = object["captures"] as! [[String: Any]]
        for index in captures.indices where captures[index]["id"] as? String == "c-2" {
            captures[index]["subcontractorID"] = "sc-1"
        }
        object["captures"] = captures

        let plain = try JSONSerialization.data(withJSONObject: object)
        let view = ExtendedSnapshot.decode(fromPlain: plain)
        XCTAssertFalse(view.isEmpty)
        XCTAssertEqual(view.subcontractorNames["sc-1"], "华鑫劳务")
        XCTAssertEqual(view.subcontractorNames["sc-2"], "恒基模架")
        XCTAssertEqual(view.subcontractorByCapture["c-2"], "sc-1")
        XCTAssertEqual(view.hazardsByCapture["c-2"]?.map(\.number), ["安字第 261219-01 号"])
        XCTAssertEqual(view.hazardsByCapture["c-3"]?.first?.status, "closed")
    }

    /// 真实 DTO 编码（不再手工改 JSON）：CaptureDTO 带 subcontractorID、快照带
    /// SubcontractorDTO section 时，宽容读取桥应直接点亮台账/周报列。
    func testRealPayloadWithNewDTOFieldsLightsUpView() throws {
        var payload = TestPackageFactory.makePayload()
        payload.captures[0].subcontractorID = "sc-1"
        payload.subcontractors = [
            SubcontractorDTO(
                id: "sc-1", name: "华鑫劳务", managerName: nil, phone: nil,
                workerCount: 10, qualification: nil,
                statusRaw: SubcontractorStatus.onRecord.rawValue,
                createdAt: TestPackageFactory.baseDate, projectId: "p-1"
            ),
        ]
        let plain = try payload.encoded()
        let view = ExtendedSnapshot.decode(fromPlain: plain)
        XCTAssertEqual(view.subcontractorByCapture["c-1"], "sc-1")
        XCTAssertEqual(view.subcontractorNames["sc-1"], "华鑫劳务")
    }

    // MARK: 查询层接通

    func testLedgerRowsCarrySubcontractorAndHazardSummary() throws {
        var extended = ExtendedSnapshot()
        extended.subcontractorNames["sc-1"] = "华鑫劳务"
        extended.subcontractorByCapture["c-2"] = "sc-1"
        extended.hazardsByCapture["c-2"] = [
            ExtendedSnapshot.HazardRef(number: "安字第 261219-01 号", status: "open")
        ]

        let rows = LedgerQuery.rows(
            from: TestPackageFactory.makePayload(),
            filter: .all,
            extended: extended
        )
        let c2 = try XCTUnwrap(rows.first { $0.id == "c-2" })
        XCTAssertEqual(c2.subcontractorName, "华鑫劳务")
        XCTAssertEqual(c2.hazardSummary, "安字第 261219-01 号 · 未整改")
        XCTAssertEqual(c2.subcontractorText, "华鑫劳务")

        // 无关联的记录如实显示「无」。
        let c1 = try XCTUnwrap(rows.first { $0.id == "c-1" })
        XCTAssertNil(c1.subcontractorName)
        XCTAssertNil(c1.hazardSummary)
        XCTAssertEqual(c1.hazardText, "")
    }

    func testDefaultParameterKeepsRowsEmptyExtended() {
        // 缺省（不传扩展视图）时行为与之前完全一致：无分包商、无隐患。
        let rows = LedgerQuery.rows(from: TestPackageFactory.makePayload(), filter: .all)
        XCTAssertTrue(rows.allSatisfy { $0.subcontractorName == nil && $0.hazardRefs.isEmpty })
    }
}

// MARK: - 周报接通（分包商列）

extension ExtendedSnapshotTests {

    /// 周报聚合：扩展视图带分包商时，隐患明细行带上责任单位名，报表据此加列。
    func testWeeklyStatsCarrySubcontractorNames() throws {
        var extended = ExtendedSnapshot()
        extended.subcontractorNames["sc-1"] = "华鑫劳务"
        extended.subcontractorByCapture["c-2"] = "sc-1"

        let payload = TestPackageFactory.makePayload()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: TestPackageFactory.baseDate)
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        let stats = WeeklyReportBuilder.aggregate(
            payload: payload,
            interval: DateInterval(start: start, end: end),
            extended: extended
        )
        let c2Row = try XCTUnwrap(stats.hazardRows.first { $0.itemName == "电线私拉乱接" })
        XCTAssertEqual(c2Row.subcontractorName, "华鑫劳务")
        // 有分包商数据 → 报表加「分包商」列。
        XCTAssertTrue(stats.hasSubcontractorData)

        // 无扩展视图（现状 v1 包）→ 不加列，行为与之前一致。
        let plainStats = WeeklyReportBuilder.aggregate(
            payload: payload,
            interval: DateInterval(start: start, end: end)
        )
        XCTAssertFalse(plainStats.hasSubcontractorData)
        XCTAssertTrue(plainStats.hazardRows.allSatisfy { $0.subcontractorName == nil })
    }

    /// 周报 PDF 冒烟：带分包商列的版式能出完整文档。
    func testWeeklyReportPDFWithSubcontractorColumn() throws {
        var extended = ExtendedSnapshot()
        extended.subcontractorNames["sc-1"] = "华鑫劳务"
        extended.subcontractorByCapture["c-2"] = "sc-1"
        extended.subcontractorByCapture["c-3"] = "sc-1"

        let payload = TestPackageFactory.makePayload()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: TestPackageFactory.baseDate)
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        let stats = WeeklyReportBuilder.aggregate(
            payload: payload,
            interval: DateInterval(start: start, end: end),
            extended: extended
        )
        let data = WeeklyReportPDF.build(
            stats: stats,
            header: WeeklyReportPDF.HeaderInfo(
                companyName: "××建设集团有限公司",
                projectName: "滨江住宅楼",
                editor: "张三",
                reviewer: "李四"
            ),
            packageName: "测试机 · 2026-12-19"
        )
        XCTAssertFalse(data.isEmpty)
        XCTAssertTrue(String(data: data.prefix(5), encoding: .ascii)?.hasPrefix("%PDF") ?? false)
    }
}
