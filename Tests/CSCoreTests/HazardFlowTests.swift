import XCTest
import SwiftData
@testable import CSCore

/// 批次 B 领域操作：隐患发起（编号/关系/分包写回/默认时限）与复查配对口径。
@MainActor
final class HazardFlowTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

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

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    private static func defaultCapturedAt() -> Date { Self.placeholderDate(2026, 12, 19) }

    private static func placeholderDate(_ y: Int, _ m: Int, _ d: Int, hour: Int = 10) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        return calendar.date(from: components)!
    }

    private func makeCapture(
        itemName: String = "临边防护缺失",
        categoryId: String = BuiltInCategory.hazard.rawValue,
        capturedAt: Date = HazardFlowTests.defaultCapturedAt(),
        projectId: String? = nil,
        in project: Project? = nil
    ) -> Capture {
        let capture = Capture(
            projectId: projectId ?? project?.id,
            categoryId: categoryId,
            itemName: itemName,
            projectNameSnapshot: project?.name ?? "工地A",
            siteNameSnapshot: "2#楼",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08
        )
        context.insert(capture)
        return capture
    }

    // MARK: - 发起

    /// 发起：编号自动生成、Capture 挂整改前关系、责任分包商写回 Capture。
    func testIssueCreatesHazardAndLinks() throws {
        let project = Project(name: "厦沙高速")
        context.insert(project)
        let subcontractor = Subcontractor(name: "××劳务")
        subcontractor.project = project
        context.insert(subcontractor)
        let capture = makeCapture(in: project)

        let hazard = try HazardFlow.issue(
            for: capture,
            subcontractor: subcontractor,
            deadline: date(2026, 12, 22),
            issuedBy: "王工",
            now: date(2026, 12, 19),
            calendar: fixedCalendar,
            in: context
        )
        try context.save()

        XCTAssertEqual(hazard.number, "安字第 261219-01 号", "当日首单流水 01")
        XCTAssertEqual(hazard.noticeNumber, hazard.number, "自动编号即通知单编号")
        XCTAssertEqual(hazard.status, .open, "发起即未整改")
        XCTAssertEqual(hazard.content, "临边防护缺失", "内容缺省取检查项")
        XCTAssertEqual(hazard.projectId, project.id)
        XCTAssertEqual(hazard.subcontractor?.id, subcontractor.id)

        XCTAssertEqual(capture.hazardBefore?.id, hazard.id, "Capture 挂整改前关系")
        XCTAssertEqual(capture.subcontractorID, subcontractor.id, "责任分包商写回 Capture 索引")
        XCTAssertEqual(hazard.beforeCaptures.map(\.id), [capture.id])

        // 取回持久化形态核对。
        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first)
        XCTAssertEqual(fetched.number, "安字第 261219-01 号")
        XCTAssertEqual(fetched.beforeCaptures.count, 1)
    }

    /// 发起：当日第二单流水递增；显式 content 覆盖检查项。
    func testIssueSequenceAndExplicitContent() throws {
        let capture1 = makeCapture()
        _ = try HazardFlow.issue(
            for: capture1, subcontractor: nil, deadline: nil, issuedBy: nil,
            now: date(2026, 12, 19), calendar: fixedCalendar, in: context
        )
        let capture2 = makeCapture(itemName: "配电箱未上锁")
        let second = try HazardFlow.issue(
            for: capture2, subcontractor: nil,
            content: "一级配电箱未上锁且无警示标识",
            deadline: nil, issuedBy: nil,
            now: date(2026, 12, 19, hour: 15), calendar: fixedCalendar, in: context
        )
        XCTAssertEqual(second.number, "安字第 261219-02 号", "同日流水递增")
        XCTAssertEqual(second.content, "一级配电箱未上锁且无警示标识", "显式内容优先于检查项")
        XCTAssertNil(second.subcontractor, "未指派如实存 nil")
    }

    /// 发起：工程自定义编号前缀生效（Project.noticePrefix）。
    func testIssueUsesProjectNoticePrefix() throws {
        let project = Project(name: "厦沙高速", noticePrefix: "厦沙安字第")
        context.insert(project)
        let capture = makeCapture(in: project)
        let hazard = try HazardFlow.issue(
            for: capture, subcontractor: nil, deadline: nil, issuedBy: nil,
            now: date(2026, 12, 19), calendar: fixedCalendar, in: context
        )
        XCTAssertEqual(hazard.number, "厦沙安字第 261219-01 号")
    }

    /// 发起：projectId 指不到库内工程 → 如实报错，不落无主单据。
    func testIssueThrowsWhenProjectMissing() {
        let capture = makeCapture(projectId: "ghost-project")
        XCTAssertThrowsError(
            try HazardFlow.issue(
                for: capture, subcontractor: nil, deadline: nil, issuedBy: nil,
                now: date(2026, 12, 19), calendar: fixedCalendar, in: context
            )
        ) { error in
            XCTAssertEqual(error as? HazardFlow.FlowError, .projectNotFound)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Hazard>()), 0, "失败不落单")
    }

    /// 默认时限：签发日为第 1 天，3 天时限收在第 3 天（12-21）当日末尾；
    /// 「限于 ×日前」含当日（时限当天整日有效）。
    func testDefaultDeadline() {
        let issued = date(2026, 12, 19, hour: 16)
        let deadline = HazardFlow.defaultDeadline(from: issued, calendar: fixedCalendar)
        XCTAssertEqual(HazardNoticePDFBuilder.dateText(deadline, calendar: fixedCalendar), "2026年12月21日", "签发日算第 1 天，第 3 天为 12-21")

        let lateSameDay = date(2026, 12, 21, hour: 23)
        XCTAssertFalse(HazardStateMachine.isOverdue(deadline: deadline, now: lateSameDay), "时限当天整日有效")
        let nextDay = date(2026, 12, 22, hour: 0)
        XCTAssertTrue(HazardStateMachine.isOverdue(deadline: deadline, now: nextDay), "过点（次日 0 点起）即超")
    }

    // MARK: - 复查配对

    private func makeAfterCandidate(
        itemName: String,
        capturedAt: Date,
        subcontractorID: String? = nil,
        project: Project? = nil
    ) -> Capture {
        let capture = Capture(
            projectId: project?.id,
            categoryId: BuiltInCategory.rectifyAfter.rawValue,
            itemName: itemName,
            projectNameSnapshot: project?.name ?? "工地A",
            siteNameSnapshot: "2#楼",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08,
            subcontractorID: subcontractorID
        )
        context.insert(capture)
        return capture
    }

    private func makePairedHazard(
        content: String = "临边防护缺失",
        subcontractor: Subcontractor?,
        createdAt: Date = HazardFlowTests.defaultCapturedAt()
    ) -> Hazard {
        let hazard = Hazard(
            number: "安字第 261219-01 号",
            subcontractor: subcontractor,
            content: content,
            createdAt: createdAt
        )
        context.insert(hazard)
        return hazard
    }

    /// 配对口径：时间序（签发后）+ 同检查项 + 同分包，全中排最前。
    func testPairingFullMatchRanksFirst() throws {
        let project = Project(name: "厦沙高速")
        context.insert(project)
        let subcontractor = Subcontractor(name: "××劳务")
        subcontractor.project = project
        context.insert(subcontractor)

        let hazard = makePairedHazard(subcontractor: subcontractor)

        // 全中：签发后 + 同检查项 + 同分包。
        let full = makeAfterCandidate(
            itemName: "临边防护缺失",
            capturedAt: date(2026, 12, 21),
            subcontractorID: subcontractor.id,
            project: project
        )
        // 只中检查项。
        let itemOnly = makeAfterCandidate(
            itemName: "临边防护缺失",
            capturedAt: date(2026, 12, 20),
            subcontractorID: "other-sub",
            project: project
        )
        // 只中分包。
        let subOnly = makeAfterCandidate(
            itemName: "别的检查项",
            capturedAt: date(2026, 12, 20, hour: 9),
            subcontractorID: subcontractor.id,
            project: project
        )
        // 门槛外：签发前拍的（时间序不符）。
        _ = makeAfterCandidate(
            itemName: "临边防护缺失",
            capturedAt: date(2026, 12, 18),
            subcontractorID: subcontractor.id,
            project: project
        )
        // 全不中。
        _ = makeAfterCandidate(
            itemName: " unrelated ",
            capturedAt: date(2026, 12, 21),
            subcontractorID: "third-sub",
            project: project
        )
        try context.save()

        let suggestions = HazardPairing.scoredSuggestions(for: hazard, candidates: context.fetchAll())
        XCTAssertEqual(suggestions.first?.capture.id, full.id, "三项全中排最前")
        XCTAssertTrue(suggestions.first?.matchedItem ?? false)
        XCTAssertTrue(suggestions.first?.matchedSubcontractor ?? false)

        let ids = suggestions.map { $0.capture.id }
        XCTAssertTrue(ids.contains(itemOnly.id), "只中检查项也进建议")
        XCTAssertTrue(ids.contains(subOnly.id), "只中分包也进建议")
        XCTAssertEqual(ids.count, 3, "建议 = 全中一条 + 单中两条；签发前拍的与全不中的不进")

        // 排序：全中 > 单中；两个单中按「离签发时间更近」在前。
        // itemOnly 离签发 24 小时、subOnly 离签发 23 小时 → subOnly 在前。
        let itemIndex = ids.firstIndex(of: itemOnly.id)!
        let subIndex = ids.firstIndex(of: subOnly.id)!
        XCTAssertLessThan(subIndex, itemIndex, "同分按离签发近者在前")
    }

    /// 配对：回收站里的与已挂其他隐患的不建议；挂本单的仍可见（幂等）。
    func testPairingExcludesTrashAndOtherHazards() throws {
        let hazard = makePairedHazard(subcontractor: nil)
        let otherHazard = Hazard(number: "安字第 261219-02 号", content: "临边防护缺失")
        context.insert(otherHazard)

        let trashed = makeAfterCandidate(itemName: "临边防护缺失", capturedAt: date(2026, 12, 20))
        trashed.deletedAt = Date.now

        let attachedElsewhere = makeAfterCandidate(itemName: "临边防护缺失", capturedAt: date(2026, 12, 20, hour: 11))
        attachedElsewhere.hazardAfter = otherHazard

        let alreadyMine = makeAfterCandidate(itemName: "临边防护缺失", capturedAt: date(2026, 12, 20, hour: 12))
        alreadyMine.hazardAfter = hazard
        try context.save()

        let suggestions = HazardPairing.suggestAfterCaptures(for: hazard, candidates: context.fetchAll())
        XCTAssertEqual(suggestions.map { $0.id }, [alreadyMine.id], "只建议已挂本单的；回收站与他人挂接的不出现")
    }

    /// 配对：双方都未指派分包商也算「同分包」（总包自查场景）。
    func testPairingBothUnassignedCountsAsSameSubcontractor() throws {
        let hazard = makePairedHazard(subcontractor: nil)
        let candidate = makeAfterCandidate(itemName: "别的检查项", capturedAt: date(2026, 12, 20), subcontractorID: nil)
        try context.save()

        let suggestions = HazardPairing.suggestAfterCaptures(for: hazard, candidates: [candidate])
        XCTAssertEqual(suggestions.map(\.id), [candidate.id], "未指派对未指派 → 同分包命中")
    }
}

private extension ModelContext {
    /// 测试辅助：全量 Capture（含已挂关系的），供配对用例一次性喂入。
    func fetchAll() -> [Capture] {
        (try? fetch(FetchDescriptor<Capture>())) ?? []
    }
}
