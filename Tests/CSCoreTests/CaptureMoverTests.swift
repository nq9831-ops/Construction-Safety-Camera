import XCTest
import SwiftData
@testable import CSCore

/// 归档移动的语义测试。
///
/// 要守住的不变量（`architecture.md` §3/§5）：
/// 1. 移动只改**索引**（`projectId` / `siteId`），绝不改写**快照**
///    （`projectNameSnapshot` / `siteNameSnapshot`）——像素里烧的名字不可逆。
/// 2. 每次实际变更都要留下 `AuditLog`，否则「照片写着工地 A、台账归在工地 B」
///    将无从追溯。
/// 3. 没有实际变化时不写日志——否则审计表会被无效记录淹没。
@MainActor
final class CaptureMoverTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        context = nil
        container = nil
    }

    private func makeCapture(
        projectId: String? = nil,
        siteId: String? = nil,
        projectName: String = "工地A",
        siteName: String = "2#楼"
    ) -> Capture {
        let capture = Capture(
            projectId: projectId,
            siteId: siteId,
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: projectName,
            siteNameSnapshot: siteName,
            lat: 31.2,
            lng: 121.4
        )
        context.insert(capture)
        return capture
    }

    private func makeProject(_ name: String, sites: [String] = []) -> Project {
        let project = Project(name: name)
        context.insert(project)
        for siteName in sites {
            let site = Site(name: siteName, lat: 0, lng: 0, project: project)
            context.insert(site)
        }
        return project
    }

    // MARK: - 索引变、快照不变

    func testMoveUpdatesArchiveFieldsButNeverSnapshots() throws {
        let target = makeProject("工地B", sites: ["3#楼"])
        let site = try XCTUnwrap(target.sites.first)
        let capture = makeCapture(projectName: "工地A", siteName: "2#楼")

        let mover = CaptureMover()
        mover.move([capture], to: target, site: site, in: context)
        try context.save()

        XCTAssertEqual(capture.projectId, target.id, "归档工程应更新")
        XCTAssertEqual(capture.siteId, site.id, "归档地点应更新")
        XCTAssertEqual(capture.projectNameSnapshot, "工地A", "快照是烧进像素的事实，永不改写")
        XCTAssertEqual(capture.siteNameSnapshot, "2#楼", "快照是烧进像素的事实，永不改写")
    }

    // MARK: - 审计留痕

    func testMoveWritesAuditLogForEachChangedField() throws {
        let target = makeProject("工地B", sites: ["3#楼"])
        let site = try XCTUnwrap(target.sites.first)
        let capture = makeCapture()

        let mover = CaptureMover()
        mover.move([capture], to: target, site: site, in: context)
        try context.save()

        let logs = capture.auditLogs
            .filter { $0.action == .move }
            .sorted { ($0.field ?? "") < ($1.field ?? "") }

        XCTAssertEqual(logs.count, 2, "工程与地点各一条变更记录")
        XCTAssertEqual(Set(logs.compactMap(\.field)), ["projectId", "siteId"])

        let projectLog = try XCTUnwrap(logs.first { $0.field == "projectId" })
        XCTAssertNil(projectLog.fromValue, "原先未归档，from 应为空")
        XCTAssertEqual(projectLog.toValue, target.id)

        let siteLog = try XCTUnwrap(logs.first { $0.field == "siteId" })
        XCTAssertEqual(siteLog.toValue, site.id)
    }

    /// 没有实际变化就不该产生日志：否则连点两次「移到这里」会写两条空记录。
    func testMovingToSameDestinationWritesNoAuditLog() throws {
        let target = makeProject("工地B", sites: ["3#楼"])
        let site = try XCTUnwrap(target.sites.first)
        let capture = makeCapture(projectId: target.id, siteId: site.id)

        let mover = CaptureMover()
        let written = mover.move([capture], to: target, site: site, in: context)
        try context.save()

        XCTAssertEqual(written, 0)
        XCTAssertTrue(capture.auditLogs.filter { $0.action == .move }.isEmpty)
    }

    // MARK: - 批量

    func testBatchMoveWritesPerCaptureLogs() throws {
        let target = makeProject("工地B")
        let a = makeCapture()
        let b = makeCapture()

        let mover = CaptureMover()
        mover.move([a, b], to: target, site: nil, in: context)
        try context.save()

        XCTAssertEqual(a.projectId, target.id)
        XCTAssertEqual(b.projectId, target.id)
        XCTAssertEqual(a.auditLogs.filter { $0.action == .move }.count, 1)
        XCTAssertEqual(b.auditLogs.filter { $0.action == .move }.count, 1, "每一条都要有自己的留痕")
    }

    // MARK: - 取消归档

    func testMoveToNilClearsArchiveAndLogsTheRemoval() throws {
        let project = makeProject("工地B")
        let capture = makeCapture(projectId: project.id)

        let mover = CaptureMover()
        mover.move([capture], to: nil, site: nil, in: context)
        try context.save()

        XCTAssertNil(capture.projectId)
        let log = try XCTUnwrap(capture.auditLogs.first { $0.action == .move })
        XCTAssertEqual(log.field, "projectId")
        XCTAssertEqual(log.fromValue, project.id)
        XCTAssertNil(log.toValue)
    }

    /// 指定地点但没指定工程时，工程应自动取该地点的上级工程——
    /// 否则会出现「地点属于工地B、记录归档在工地A」的错位。
    func testSiteImpliesItsProject() throws {
        let project = makeProject("工地B", sites: ["3#楼"])
        let site = try XCTUnwrap(project.sites.first)
        let capture = makeCapture()

        let mover = CaptureMover()
        mover.move([capture], to: nil, site: site, in: context)
        try context.save()

        XCTAssertEqual(capture.projectId, project.id)
        XCTAssertEqual(capture.siteId, site.id)
    }
}
