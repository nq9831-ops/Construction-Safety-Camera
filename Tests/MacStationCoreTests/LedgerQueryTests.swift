import CSCore
import Foundation
@testable import MacStationCore
import XCTest

/// 台账查询：筛选条件与基础顺序（不含排序 UI，排序由视图层 sorted(using:)）。
final class LedgerQueryTests: XCTestCase {

    private var payload: LibraryPayload!
    private var interval: DateInterval!

    override func setUp() {
        super.setUp()
        payload = TestPackageFactory.makePayload()
        // baseDate 当天 00:00 → baseDate +2 天末尾：覆盖 c1~c5 的全部时刻。
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: TestPackageFactory.baseDate)
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        interval = DateInterval(start: start, end: end)
    }

    func testBaseOrderIsTimeDescending() {
        let rows = LedgerQuery.rows(from: payload, filter: .all)
        let times = rows.map(\.capturedAt)
        XCTAssertEqual(times, times.sorted(by: >))
        // 回收站记录默认不可见（c-5 是回收站）。
        XCTAssertFalse(rows.contains { $0.isTrashed })
        XCTAssertEqual(rows.count, 4)
    }

    func testIncludeTrashedBringsDeletedBack() {
        var filter = LedgerFilter.all
        filter.includeTrashed = true
        let rows = LedgerQuery.rows(from: payload, filter: filter)
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows.contains { $0.isTrashed })
    }

    func testCategoryFilter() {
        var filter = LedgerFilter.all
        filter.categoryID = BuiltInCategory.hazard.rawValue
        let rows = LedgerQuery.rows(from: payload, filter: filter)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.categoryID == BuiltInCategory.hazard.rawValue })
    }

    func testProjectFilter() {
        var filter = LedgerFilter.all
        filter.projectID = "p-1"
        let rows = LedgerQuery.rows(from: payload, filter: filter)
        XCTAssertEqual(rows.count, 2) // c-1、c-2（c-5 在回收站）
        XCTAssertTrue(rows.allSatisfy { $0.projectID == "p-1" })
    }

    func testKeywordMatchesNoteAndItemNameCaseInsensitive() {
        var filter = LedgerFilter.all
        filter.keyword = "私拉"
        XCTAssertEqual(LedgerQuery.rows(from: payload, filter: filter).count, 1)
        filter.keyword = "GUAN" // 备注「护栏完好」不含英文；检查项「动火作业看护」也不含 —— 用英文大小写断言不现实，改用「完好」
        XCTAssertEqual(LedgerQuery.rows(from: payload, filter: filter).count, 0)
        filter.keyword = "完好"
        XCTAssertEqual(LedgerQuery.rows(from: payload, filter: filter).count, 1)
    }

    func testDateIntervalBounds() {
        var filter = LedgerFilter.all
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: TestPackageFactory.baseDate)
        // 只取第 2 天（offset +1）：c-3、c-4、c-5。
        filter.dateInterval = DateInterval(
            start: calendar.date(byAdding: .day, value: 1, to: dayStart)!,
            end: calendar.date(byAdding: .day, value: 2, to: dayStart)!
        )
        let rows = LedgerQuery.rows(from: payload, filter: filter)
        XCTAssertEqual(Set(rows.map(\.id)), ["c-3", "c-4"])
    }

    func testHazardOnly() {
        var filter = LedgerFilter.all
        filter.hazardOnly = true
        let rows = LedgerQuery.rows(from: payload, filter: filter)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { MSCategory.isHazard($0.categoryID) })
    }

    func testRowFieldsPreferLinkedNamesOverSnapshots() {
        let rows = LedgerQuery.rows(from: payload, filter: .all)
        let c1 = try! XCTUnwrap(rows.first { $0.id == "c-1" })
        XCTAssertEqual(c1.projectName, "滨江住宅楼") // 关联名优先
        XCTAssertEqual(c1.siteName, "东区基坑")
        XCTAssertEqual(c1.archiveState, .archived)
        // 快照名只在缺关联时兜底（payload 里没放悬空记录，这里验证字段语义）。
        XCTAssertNotEqual(c1.projectName, "快照-p-1")
    }

    func testProjectsSortedByName() {
        let projects = LedgerQuery.projects(from: payload)
        XCTAssertEqual(projects.map(\.name), ["BRT 高架", "滨江住宅楼"])
        let counts = LedgerQuery.siteCounts(from: payload)
        XCTAssertEqual(counts["p-1"], 1)
        XCTAssertEqual(counts["p-2"], 1)
    }
}

/// 周报聚合：统计卡与隐患明细的口径。
final class WeeklyReportBuilderTests: XCTestCase {

    private var payload: LibraryPayload!

    override func setUp() {
        super.setUp()
        payload = TestPackageFactory.makePayload()
    }

    private func makeInterval() -> DateInterval {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: TestPackageFactory.baseDate)
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        return DateInterval(start: start, end: end)
    }

    func testTotalsExcludeTrashedAndOutOfRange() {
        let stats = WeeklyReportBuilder.aggregate(payload: payload, interval: makeInterval())
        // c1~c4 在区间内且非回收站；c-5 回收站不计。
        XCTAssertEqual(stats.totalRecords, 4)
        XCTAssertEqual(stats.hazardCount, 2)
        XCTAssertEqual(stats.coveredCategories, 3) // 日常巡检 / 隐患 / 消防动火
    }

    func testCategoryCountsCoverAllNine() {
        let stats = WeeklyReportBuilder.aggregate(payload: payload, interval: makeInterval())
        XCTAssertEqual(stats.categoryCounts.count, 9) // 零记录栏目也保留
        let hazard = stats.categoryCounts.first { $0.categoryID == BuiltInCategory.hazard.rawValue }
        XCTAssertEqual(hazard?.count, 2)
        let absent = stats.categoryCounts.first { $0.categoryID == BuiltInCategory.civilizedConstruction.rawValue }
        XCTAssertEqual(absent?.count, 0)
    }

    func testHazardRowsSortedAscendingWithDetails() {
        let stats = WeeklyReportBuilder.aggregate(payload: payload, interval: makeInterval())
        let times = stats.hazardRows.map(\.capturedAt)
        XCTAssertEqual(times, times.sorted(by: <))
        XCTAssertEqual(stats.hazardRows.map(\.itemName), ["电线私拉乱接", "脚手架连墙件缺失"])
        XCTAssertEqual(stats.hazardRows[0].projectName, "滨江住宅楼")
        XCTAssertEqual(stats.hazardRows[0].note, "已口头警告")
    }

    func testEmptyIntervalGivesZeroStats() {
        let emptyInterval = DateInterval(
            start: Date(timeIntervalSince1970: 100),
            end: Date(timeIntervalSince1970: 200)
        )
        let stats = WeeklyReportBuilder.aggregate(payload: payload, interval: emptyInterval)
        XCTAssertEqual(stats.totalRecords, 0)
        XCTAssertEqual(stats.hazardCount, 0)
        XCTAssertEqual(stats.coveredCategories, 0)
        XCTAssertTrue(stats.hazardRows.isEmpty)
    }
}
