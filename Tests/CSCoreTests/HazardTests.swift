import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class HazardTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    /// 固定时区的历法：编号测试的可复现基准（不随本机时区漂移）。
    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        guard let timeZone = TimeZone(identifier: "Asia/Shanghai") else {
            return calendar
        }
        calendar.timeZone = timeZone
        return calendar
    }

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    // MARK: - 状态机

    /// 主线：未整改 → 待复查 → 已闭环。
    func testMainlineTransitions() {
        XCTAssertTrue(HazardStateMachine.canTransition(from: .open, to: .pendingReview))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .pendingReview, to: .closed))
        // 主线不能跳步：未整改直接闭环、闭环复活都不允许。
        XCTAssertFalse(HazardStateMachine.canTransition(from: .open, to: .closed))
        XCTAssertFalse(HazardStateMachine.canTransition(from: .closed, to: .open))
        XCTAssertFalse(HazardStateMachine.canTransition(from: .closed, to: .pendingReview))
    }

    /// 旁路：超期、复查退回、重大判定。
    func testSideTransitions() {
        // 超期可从未整改/待复查进入；补改后可重新申请复查。
        XCTAssertTrue(HazardStateMachine.canTransition(from: .open, to: .overdue))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .pendingReview, to: .overdue))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .overdue, to: .pendingReview))
        // 复查不合格退回整改。
        XCTAssertTrue(HazardStateMachine.canTransition(from: .pendingReview, to: .open))
        // 任一未闭环状态可判定重大；重大治理完成走复查验收。
        XCTAssertTrue(HazardStateMachine.canTransition(from: .open, to: .major))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .pendingReview, to: .major))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .overdue, to: .major))
        XCTAssertTrue(HazardStateMachine.canTransition(from: .major, to: .pendingReview))
        // 重大不是免检通道：重大直接闭环同样不允许。
        XCTAssertFalse(HazardStateMachine.canTransition(from: .major, to: .closed))
        XCTAssertFalse(HazardStateMachine.canTransition(from: .closed, to: .major))
    }

    /// 合法流转全集与逐项判定一致（allowedTransitions 是 canTransition 的穷举视图）。
    func testAllowedTransitionsConsistentWithCanTransition() {
        for from in HazardStatus.allCases {
            let allowed = HazardStateMachine.allowedTransitions(from: from)
            for to in HazardStatus.allCases {
                XCTAssertEqual(
                    allowed.contains(to),
                    HazardStateMachine.canTransition(from: from, to: to),
                    "from \(from.rawValue) → to \(to.rawValue) 两套判定必须一致"
                )
            }
        }
        XCTAssertEqual(HazardStateMachine.allowedTransitions(from: .closed), [], "closed 是终态")
        XCTAssertEqual(HazardStateMachine.transitions.count, HazardStatus.allCases.count,
                       "每个状态都必须有明确的流转集")
    }

    /// 超期判定纯函数：无时限不判，过点判超，未到不判。
    func testIsOverdue() {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        XCTAssertFalse(HazardStateMachine.isOverdue(deadline: nil, now: now), "无时限不判超期")
        XCTAssertFalse(
            HazardStateMachine.isOverdue(deadline: now.addingTimeInterval(3600), now: now),
            "时限未到"
        )
        XCTAssertTrue(
            HazardStateMachine.isOverdue(deadline: now.addingTimeInterval(-1), now: now),
            "过点即超"
        )
        XCTAssertFalse(
            HazardStateMachine.isOverdue(deadline: now, now: now),
            "边界：恰在时限点上不算超期（「限于 ×日前」含当日）"
        )
    }

    /// 实体默认状态 = 未整改。
    func testDefaultStatusIsOpen() {
        let hazard = Hazard(number: "安字第 261219-01 号", content: "临边防护缺失")
        XCTAssertEqual(hazard.status, .open)
        XCTAssertEqual(hazard.statusRaw, HazardStatus.open.rawValue)
    }

    // MARK: - 编号生成（可复现）

    /// 形制：`安字第 YYMMDD-NN 号`；空集合当日从 01 起。
    func testFirstNumberOfDayFormat() throws {
        let date = try date(from: "2026-12-19 09:30:00")
        let number = HazardNumberGenerator.next(
            existing: [], date: date, calendar: fixedCalendar
        )
        XCTAssertEqual(number, "安字第 261219-01 号")
    }

    /// 可复现：同样的（已有编号集合， 日期）必得同一编号。
    func testReproducibleForSameInputs() throws {
        let date = try date(from: "2026-12-19 09:30:00")
        let first = HazardNumberGenerator.next(existing: [], date: date, calendar: fixedCalendar)
        let second = HazardNumberGenerator.next(existing: [], date: date, calendar: fixedCalendar)
        XCTAssertEqual(first, second)
    }

    /// 当日流水递增；其他日期的编号不干扰。
    func testSequenceIncrementsPerDay() throws {
        let today = try date(from: "2026-12-19 09:30:00")
        let existing = [
            "安字第 261219-01 号",
            "安字第 261219-02 号",
            "安字第 261218-07 号", // 昨日的不算
            "厦沙高速安字第 261219-05 号", // 其他前缀的同日也占号（防撞号）
        ]
        let next = HazardNumberGenerator.next(existing: existing, date: today, calendar: fixedCalendar)
        XCTAssertEqual(next, "安字第 261219-06 号", "同日最大流水 +1，跨前缀防撞")
    }

    /// 跨日换日期令牌，流水重排从 01 起。
    func testSequenceResetsOnNewDay() throws {
        let today = try date(from: "2026-12-19 09:30:00")
        let existing = ["安字第 261218-99 号"]
        let next = HazardNumberGenerator.next(existing: existing, date: today, calendar: fixedCalendar)
        XCTAssertEqual(next, "安字第 261219-01 号")
    }

    /// 前缀可配置（Project.noticePrefix），后缀「号」与空格形制不变。
    func testCustomPrefix() throws {
        let date = try date(from: "2026-12-19 09:30:00")
        let number = HazardNumberGenerator.next(
            existing: [], date: date, prefix: "厦沙高速安字第", calendar: fixedCalendar
        )
        XCTAssertEqual(number, "厦沙高速安字第 261219-01 号")
    }

    /// 同日超过 99 单不截位：100 号与前 99 号不撞，且可被 parse 复原。
    func testSequenceBeyond99() throws {
        let date = try date(from: "2026-12-19 09:30:00")
        var existing = (1...99).map {
            HazardNumberGenerator.formatted(prefix: "安字第", dateToken: "261219", sequence: $0)
        }
        existing.append("安字第 261219-99 号")
        let next = HazardNumberGenerator.next(existing: existing, date: date, calendar: fixedCalendar)
        XCTAssertEqual(next, "安字第 261219-100 号")
        XCTAssertEqual(HazardNumberGenerator.parse(next)?.sequence, 100)
    }

    /// 解析：标准形制取（日期令牌， 流水）；不合形制如实返回 nil。
    func testParse() {
        XCTAssertEqual(HazardNumberGenerator.parse("安字第 261219-01 号")?.dateToken, "261219")
        XCTAssertEqual(HazardNumberGenerator.parse("安字第 261219-01 号")?.sequence, 1)
        XCTAssertEqual(HazardNumberGenerator.parse("安字第 261218-7 号")?.sequence, 7)
        XCTAssertNil(HazardNumberGenerator.parse("没有编号"))
        XCTAssertNil(HazardNumberGenerator.parse("261219 无流水"))
    }

    private func date(from string: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = fixedCalendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return try XCTUnwrap(formatter.date(from: string))
    }

    // MARK: - 实体与关系

    /// 整改前/后 Capture 关系：可挂多张、角色可辨。
    func testBeforeAfterCaptureRelations() throws {
        let hazard = Hazard(number: "安字第 261219-01 号", content: "临边防护缺失")
        context.insert(hazard)
        let before = Capture(
            categoryId: BuiltInCategory.rectifyBefore.rawValue,
            itemName: "整改前",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼",
            lat: 24.79, lng: 118.08
        )
        let after = Capture(
            categoryId: BuiltInCategory.rectifyAfter.rawValue,
            itemName: "整改后",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼",
            lat: 24.79, lng: 118.08
        )
        context.insert(before)
        context.insert(after)
        before.hazardBefore = hazard
        after.hazardAfter = hazard
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first)
        XCTAssertEqual(fetched.beforeCaptures.map(\.id), [before.id])
        XCTAssertEqual(fetched.afterCaptures.map(\.id), [after.id])
    }

    /// 证据引用语义：删隐患不带走照片，删照片不动隐患单据（双向 .nullify）。
    func testNullifyBothDirections() throws {
        let hazard = Hazard(number: "安字第 261219-01 号", content: "临边防护缺失")
        context.insert(hazard)
        let before = Capture(
            categoryId: BuiltInCategory.rectifyBefore.rawValue,
            itemName: "整改前",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼",
            lat: 24.79, lng: 118.08
        )
        context.insert(before)
        before.hazardBefore = hazard
        try context.save()

        // 删照片：隐患存活，数组摘除该张。
        context.delete(before)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Hazard>()), 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Hazard>()).first?.beforeCaptures.count, 0)

        // 删隐患：照片（另一张新挂的）存活，反向指针置空。
        let hazard2 = Hazard(number: "安字第 261219-02 号", content: "配电箱未上锁")
        context.insert(hazard2)
        let after = Capture(
            categoryId: BuiltInCategory.rectifyAfter.rawValue,
            itemName: "整改后",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼",
            lat: 24.79, lng: 118.08
        )
        context.insert(after)
        after.hazardAfter = hazard2
        try context.save()
        context.delete(hazard2)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 1, "证据照片不随隐患删除")
        XCTAssertNil(try context.fetch(FetchDescriptor<Capture>()).first?.hazardAfter)
    }

    /// 五要素（853 号令 §17）：可选组，五项齐备才算齐。
    func testMajorFiveElements() {
        var hazard = Hazard(number: "安字第 261219-01 号", content: "深基坑支护变形")
        XCTAssertFalse(hazard.hasMajorFiveElements, "未建档不算齐")

        hazard.majorMeasures = "卸载+加密监测"
        hazard.majorResponsibility = "××劳务（责任人：赵队长）"
        hazard.majorFunds = "已列支 8 万元"
        hazard.majorEmergencyPlan = "应急预案已报备"
        XCTAssertFalse(hazard.hasMajorFiveElements, "缺时限不算齐")

        hazard.majorPlanDeadline = Date(timeIntervalSince1970: 1_770_000_000)
        XCTAssertTrue(hazard.hasMajorFiveElements)

        // 空串视同没填，不能糊弄过关。
        hazard.majorMeasures = " "
        XCTAssertFalse(hazard.hasMajorFiveElements)
    }
}
