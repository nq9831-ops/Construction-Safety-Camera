import SwiftData
import XCTest
@testable import CSCore

/// 隐患闭环端到端（关键路径自动化）：
/// 建单（编号/五要素/时限）→ 状态机合法流转（发起→整改回复→复查→关闭/驳回）→
/// 非法流转被拒 → 超期判定 → 复查配对推荐 → 临时磁盘 ModelContainer 持久化后重读一致。
///
/// 全部固定时钟与固定时区历法，不依赖相机/真机/网络。
@MainActor
final class HazardClosureEndToEndTests: XCTestCase {

    // MARK: - 夹具

    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 10, minute: Int = 0, second: Int = 0) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        components.minute = minute
        components.second = second
        return fixedCalendar.date(from: components)!
    }

    /// 临时目录上的磁盘容器（真实落盘，可关闭后重新打开验证持久化）。
    private func makeDiskContainer(storeURL: URL) throws -> ModelContainer {
        let schema = Schema(ModelContainerFactory.schemaModels)
        let configuration = ModelConfiguration(schema: schema, url: storeURL)
        return try ModelContainer(for: schema, configurations: configuration)
    }

    private func makeTemporaryStoreURL() throws -> (directory: URL, storeURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HazardClosure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("closure.store"))
    }

    private func makeCapture(
        itemName: String = "临边防护缺失",
        categoryId: String = BuiltInCategory.hazard.rawValue,
        capturedAt: Date,
        project: Project,
        subcontractorID: String? = nil,
        in context: ModelContext
    ) -> Capture {
        let capture = Capture(
            projectId: project.id,
            categoryId: categoryId,
            itemName: itemName,
            projectNameSnapshot: project.name,
            siteNameSnapshot: "2#楼",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08,
            subcontractorID: subcontractorID
        )
        context.insert(capture)
        return capture
    }

    /// 与 App 层 `AppEnvironment.transitionHazard` 同口径的守门流转（状态机裁决通过才落库）。
    @discardableResult
    private func transition(
        _ hazard: Hazard,
        to status: HazardStatus,
        reviewResult: String? = nil,
        at moment: Date,
        in context: ModelContext
    ) throws -> Bool {
        guard HazardStateMachine.canTransition(from: hazard.status, to: status) else {
            return false
        }
        hazard.status = status
        if status == .closed || status == .open {
            hazard.reviewedAt = moment
            hazard.reviewResult = reviewResult
        }
        try context.save()
        return true
    }

    private func fillMajorFiveElements(_ hazard: Hazard, planDeadline: Date) {
        hazard.majorMeasures = "立即卸载并加密监测"
        hazard.majorResponsibility = "××劳务（责任人：赵队长）"
        hazard.majorFunds = "安全文明施工费列支 8 万元"
        hazard.majorPlanDeadline = planDeadline
        hazard.majorEmergencyPlan = "按深基坑应急预案 A-3 执行"
    }

    // MARK: - 闭环主流程 + 磁盘持久化

    /// 全链路：磁盘库建单（编号/时限/分包/证据）→ 整改回复 → 复查驳回 → 再报 →
    /// 复查关闭 → 非法流转被拒 → 关闭容器重开重读，全部字段与关系一致。
    func testFullClosureFlowPersistsAcrossDiskReopen() throws {
        let (directory, storeURL) = try makeTemporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let issuedAt = date(2026, 12, 19, hour: 9, minute: 30)
        let deadline = HazardFlow.defaultDeadline(from: issuedAt, calendar: fixedCalendar)
        var hazardId = ""
        var beforeCaptureId = ""
        var afterCaptureId = ""
        var subcontractorId = ""

        do {
            let container = try makeDiskContainer(storeURL: storeURL)
            let context = ModelContext(container)

            let project = Project(
                name: "厦沙高速",
                noticePrefix: "厦沙安字第",
                parentCompanyTitle: "中铁十二局集团第×工程有限公司"
            )
            context.insert(project)
            let subcontractor = Subcontractor(
                name: "××劳务分包有限公司", managerName: "赵队长", workerCount: 120, project: project
            )
            context.insert(subcontractor)
            subcontractorId = subcontractor.id

            let before = makeCapture(capturedAt: issuedAt, project: project, in: context)
            beforeCaptureId = before.id

            let hazard = try HazardFlow.issue(
                for: before,
                subcontractor: subcontractor,
                content: "临边防护栏杆缺失",
                location: "2#楼东侧 12 层临边",
                rectificationAdvice: "补齐定型化防护栏杆并挂警示牌",
                deadline: deadline,
                issuedBy: "王工",
                now: issuedAt,
                calendar: fixedCalendar,
                in: context
            )
            try context.save()
            hazardId = hazard.id

            // 建单断言：编号、通知单号、状态、时限、五要素尚未建档。
            XCTAssertEqual(hazard.number, "厦沙安字第 261219-01 号", "工程前缀 + 当日首单")
            XCTAssertEqual(hazard.noticeNumber, hazard.number)
            XCTAssertEqual(hazard.status, .open)
            XCTAssertEqual(hazard.deadline, deadline)
            XCTAssertEqual(
                HazardNoticePDFBuilder.dateText(deadline, calendar: fixedCalendar),
                "2026年12月21日",
                "默认 3 天时限：签发日算第 1 天，收在第 3 天当日末尾"
            )
            XCTAssertFalse(hazard.hasMajorFiveElements, "普通隐患不要求五要素")
            XCTAssertEqual(hazard.beforeCaptures.map(\.id), [beforeCaptureId])

            // ① 发起 → 整改回复 → 待复查（安全员代记）。
            hazard.rectificationReply = "已按通知单要求补齐防护栏杆，整改完成。"
            hazard.replyItems = ["补装 1.2m 定型化栏杆 18m", "悬挂当心坠落警示牌 4 块"]
            try context.save()
            XCTAssertTrue(
                try transition(
                    hazard, to: .pendingReview,
                    at: date(2026, 12, 20, hour: 15), in: context
                ),
                "open → pendingReview 合法"
            )

            // ② 复查不合格 → 退回整改（记录结论与时间）。
            let rejectAt = date(2026, 12, 21, hour: 9)
            XCTAssertTrue(
                try transition(
                    hazard, to: .open,
                    reviewResult: "复查不合格：西端立杆间距仍超 2m",
                    at: rejectAt, in: context
                )
            )
            XCTAssertEqual(hazard.reviewResult, "复查不合格：西端立杆间距仍超 2m")
            XCTAssertEqual(hazard.reviewedAt, rejectAt)

            // ③ 补改完成再申请复查，挂接整改后证据。
            let after = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 21, hour: 14),
                project: project,
                subcontractorID: subcontractorId,
                in: context
            )
            afterCaptureId = after.id
            XCTAssertTrue(
                try transition(hazard, to: .pendingReview, at: date(2026, 12, 21, hour: 16), in: context)
            )
            after.hazardAfter = hazard
            try context.save()
            XCTAssertEqual(hazard.afterCaptures.map(\.id), [afterCaptureId])

            // ④ 复查合格 → 关闭（终态）。
            let closeAt = date(2026, 12, 22, hour: 8)
            XCTAssertTrue(
                try transition(
                    hazard, to: .closed,
                    reviewResult: "复查合格，销号",
                    at: closeAt, in: context
                )
            )
            XCTAssertEqual(hazard.status, .closed)
            XCTAssertEqual(hazard.reviewedAt, closeAt)

            // ⑤ 终态非法流转被拒：状态、结论、时间均不得被改动。
            XCTAssertFalse(try transition(hazard, to: .open, at: date(2026, 12, 23), in: context))
            XCTAssertFalse(try transition(hazard, to: .pendingReview, at: date(2026, 12, 23), in: context))
            XCTAssertFalse(try transition(hazard, to: .overdue, at: date(2026, 12, 23), in: context))
            XCTAssertFalse(try transition(hazard, to: .major, at: date(2026, 12, 23), in: context))
            XCTAssertFalse(try transition(hazard, to: .closed, at: date(2026, 12, 23), in: context))
            XCTAssertEqual(hazard.status, .closed)
            XCTAssertEqual(hazard.reviewResult, "复查合格，销号")
            XCTAssertEqual(hazard.reviewedAt, closeAt)
        }

        // 关闭原容器后重新打开同一磁盘库：全部字段与关系一致。
        do {
            let reopened = try makeDiskContainer(storeURL: storeURL)
            let context = ModelContext(reopened)
            let hazard = try XCTUnwrap(
                try context.fetch(FetchDescriptor<Hazard>()).first { $0.id == hazardId }
            )
            XCTAssertEqual(hazard.number, "厦沙安字第 261219-01 号")
            XCTAssertEqual(hazard.noticeNumber, "厦沙安字第 261219-01 号")
            XCTAssertEqual(hazard.content, "临边防护栏杆缺失")
            XCTAssertEqual(hazard.location, "2#楼东侧 12 层临边")
            XCTAssertEqual(hazard.rectificationAdvice, "补齐定型化防护栏杆并挂警示牌")
            XCTAssertEqual(hazard.issuedBy, "王工")
            XCTAssertEqual(hazard.deadline, deadline)
            XCTAssertEqual(hazard.status, .closed)
            XCTAssertEqual(hazard.rectificationReply, "已按通知单要求补齐防护栏杆，整改完成。")
            XCTAssertEqual(hazard.replyItems, ["补装 1.2m 定型化栏杆 18m", "悬挂当心坠落警示牌 4 块"])
            XCTAssertEqual(hazard.reviewResult, "复查合格，销号")
            XCTAssertEqual(hazard.reviewedAt, date(2026, 12, 22, hour: 8))
            XCTAssertEqual(hazard.subcontractor?.id, subcontractorId, "受检单位关系应持久化")
            XCTAssertEqual(hazard.subcontractor?.name, "××劳务分包有限公司")
            XCTAssertEqual(hazard.beforeCaptures.map(\.id), [beforeCaptureId], "整改前证据关系应持久化")
            XCTAssertEqual(hazard.afterCaptures.map(\.id), [afterCaptureId], "整改后证据关系应持久化")

            let before = try XCTUnwrap(
                try context.fetch(FetchDescriptor<Capture>()).first { $0.id == beforeCaptureId }
            )
            XCTAssertEqual(before.hazardBefore?.id, hazardId, "反向指针应持久化")
            let after = try XCTUnwrap(
                try context.fetch(FetchDescriptor<Capture>()).first { $0.id == afterCaptureId }
            )
            XCTAssertEqual(after.hazardAfter?.id, hazardId, "反向指针应持久化")
            XCTAssertEqual(after.subcontractorID, subcontractorId)
        }
    }

    /// 驳回分支：open → pendingReview → open（复查不合格退回）→ pendingReview → closed；
    /// 每一步的流转合法性与状态均符合状态机。
    func testRejectAndReapplyBranch() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let hazard = Hazard(
            number: "安字第 261219-01 号",
            content: "配电箱未上锁",
            deadline: date(2026, 12, 22, hour: 23, minute: 59, second: 59),
            createdAt: date(2026, 12, 19)
        )
        context.insert(hazard)
        try context.save()

        XCTAssertTrue(try transition(hazard, to: .pendingReview, at: date(2026, 12, 20), in: context))
        XCTAssertTrue(
            try transition(
                hazard, to: .open,
                reviewResult: "复查不合格：箱门仍未上锁",
                at: date(2026, 12, 20, hour: 12), in: context
            )
        )
        XCTAssertEqual(hazard.status, .open)
        XCTAssertEqual(hazard.reviewResult, "复查不合格：箱门仍未上锁")
        XCTAssertTrue(try transition(hazard, to: .pendingReview, at: date(2026, 12, 21), in: context))
        XCTAssertTrue(
            try transition(
                hazard, to: .closed,
                reviewResult: "复查合格，销号",
                at: date(2026, 12, 22), in: context
            )
        )
        XCTAssertEqual(hazard.status, .closed)
        XCTAssertEqual(hazard.reviewedAt, date(2026, 12, 22))
    }

    /// 超期分支：open → overdue → pendingReview → closed；超期只可补改复查或判重大。
    func testOverdueBranchAndRecovery() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let deadline = date(2026, 12, 21, hour: 23, minute: 59, second: 59)
        let hazard = Hazard(
            number: "安字第 261219-02 号",
            content: "脚手架连墙件缺失",
            deadline: deadline,
            createdAt: date(2026, 12, 19)
        )
        context.insert(hazard)
        try context.save()

        // 时限点上不判超期，次日 0 点起判超。
        XCTAssertFalse(hazard.isOverdue(now: deadline))
        XCTAssertTrue(hazard.isOverdue(now: date(2026, 12, 22, hour: 0)))
        XCTAssertFalse(try transition(hazard, to: .closed, at: date(2026, 12, 22), in: context), "未整改不得直接闭环")
        XCTAssertTrue(try transition(hazard, to: .overdue, at: date(2026, 12, 22), in: context))
        XCTAssertEqual(hazard.status, .overdue)

        // 超期状态不能退回 open、不能直接 closed。
        XCTAssertFalse(try transition(hazard, to: .open, at: date(2026, 12, 22), in: context))
        XCTAssertFalse(try transition(hazard, to: .closed, at: date(2026, 12, 22), in: context))

        // 补改完成申请复查 → 关闭。
        XCTAssertTrue(try transition(hazard, to: .pendingReview, at: date(2026, 12, 23), in: context))
        XCTAssertTrue(
            try transition(hazard, to: .closed, reviewResult: "复查合格，销号", at: date(2026, 12, 24), in: context)
        )
        XCTAssertEqual(hazard.status, .closed)
    }

    /// 重大隐患：判定 → 五要素建档校验 → 治理完成提交复查 → 关闭；重大不得跳步闭环。
    func testMajorHazardFiveElementsAndFlow() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let hazard = Hazard(
            number: "安字第 261219-03 号",
            content: "深基坑支护变形",
            deadline: date(2026, 12, 22),
            createdAt: date(2026, 12, 19)
        )
        context.insert(hazard)
        try context.save()

        XCTAssertTrue(try transition(hazard, to: .major, at: date(2026, 12, 19, hour: 11), in: context))
        XCTAssertFalse(hazard.hasMajorFiveElements, "刚判定重大时五要素未建档")
        XCTAssertFalse(try transition(hazard, to: .closed, at: date(2026, 12, 20), in: context), "重大不得直接闭环")
        XCTAssertFalse(try transition(hazard, to: .open, at: date(2026, 12, 20), in: context), "重大只能提交复查")

        // 逐项补齐，最后一项缺失仍不算齐。
        hazard.majorMeasures = "卸载+加密监测"
        hazard.majorResponsibility = "××劳务"
        hazard.majorFunds = "列支 8 万元"
        hazard.majorPlanDeadline = date(2026, 12, 25)
        XCTAssertFalse(hazard.hasMajorFiveElements, "缺应急预案不算齐")
        hazard.majorEmergencyPlan = "应急预案已报备"
        XCTAssertTrue(hazard.hasMajorFiveElements, "五要素齐备")
        try context.save()

        XCTAssertTrue(try transition(hazard, to: .pendingReview, at: date(2026, 12, 26), in: context))
        XCTAssertTrue(
            try transition(hazard, to: .closed, reviewResult: "验收合格，销号", at: date(2026, 12, 27), in: context)
        )

        // 重新取回核对五要素持久化。
        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first)
        XCTAssertTrue(fetched.hasMajorFiveElements)
        XCTAssertEqual(fetched.majorPlanDeadline, date(2026, 12, 25))
        XCTAssertEqual(fetched.status, .closed)
    }

    /// 非法流转穷举：状态机表之外的所有组合一律被拒且状态不变。
    func testIllegalTransitionsExhaustivelyRejected() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        var rejectedCount = 0

        for from in HazardStatus.allCases {
            for to in HazardStatus.allCases where !HazardStateMachine.canTransition(from: from, to: to) {
                let hazard = Hazard(number: "安字第 261219-99 号", content: "非法流转样本", status: from)
                context.insert(hazard)
                let ok = try transition(hazard, to: to, at: date(2026, 12, 20), in: context)
                XCTAssertFalse(ok, "\(from.rawValue) → \(to.rawValue) 应被拒绝")
                XCTAssertEqual(hazard.status, from, "被拒后状态不得变化")
                rejectedCount += 1
                context.delete(hazard)
            }
        }
        // 5 个状态共 25 组合，合法 10 条（open 3 + pendingReview 4 + overdue 2 + major 1 + closed 0）。
        XCTAssertEqual(rejectedCount, 15, "应覆盖全部 15 条非法组合")
        XCTAssertFalse(HazardStateMachine.canTransition(from: .closed, to: .closed), "重复销号不合法")
        XCTAssertFalse(HazardStateMachine.canTransition(from: .open, to: .open), "原地流转不合法")
    }

    /// 超期判定边界：无时限不判、恰在时限点不判、过 1 秒即判；
    /// 默认时限 days 参数（1 天 / 7 天）与起算日时刻无关（按日末尾收口）。
    func testOverdueBoundaryAndDefaultDeadlineDays() throws {
        let issued = date(2026, 12, 19, hour: 23, minute: 50)
        let oneDay = HazardFlow.defaultDeadline(from: issued, days: 1, calendar: fixedCalendar)
        let sevenDays = HazardFlow.defaultDeadline(from: issued, days: 7, calendar: fixedCalendar)
        XCTAssertEqual(
            HazardNoticePDFBuilder.dateText(oneDay, calendar: fixedCalendar),
            "2026年12月19日",
            "1 天时限收在签发当日末尾"
        )
        XCTAssertEqual(
            HazardNoticePDFBuilder.dateText(sevenDays, calendar: fixedCalendar),
            "2026年12月25日",
            "7 天时限：签发日算第 1 天，收在第 7 天"
        )
        XCTAssertEqual(
            HazardNoticePDFBuilder.dateText(oneDay, calendar: fixedCalendar),
            HazardNoticePDFBuilder.dateText(
                HazardFlow.defaultDeadline(from: date(2026, 12, 19, hour: 0), days: 1, calendar: fixedCalendar),
                calendar: fixedCalendar
            ),
            "同日不同时刻签发，时限落在同一日末尾"
        )

        XCTAssertFalse(HazardStateMachine.isOverdue(deadline: nil, now: date(2026, 12, 25)))
        XCTAssertFalse(HazardStateMachine.isOverdue(deadline: sevenDays, now: sevenDays))
        XCTAssertTrue(HazardStateMachine.isOverdue(deadline: sevenDays, now: sevenDays.addingTimeInterval(1)))

        // 实体口径与纯函数一致：无时限不超期。
        let noDeadline = Hazard(number: "安字第 261219-04 号", content: "未限期", deadline: nil)
        XCTAssertFalse(noDeadline.isOverdue(now: date(2026, 12, 31)))
        let limited = Hazard(number: "安字第 261219-05 号", content: "限期", deadline: oneDay)
        XCTAssertFalse(limited.isOverdue(now: oneDay))
        XCTAssertTrue(limited.isOverdue(now: oneDay.addingTimeInterval(1)))
    }

    /// 编号跨日重排、同日递增、跨前缀防撞（建单闭环的编号契约）。
    func testIssueNumberingAcrossDayAndExistingHazards() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let project = Project(name: "厦沙高速")
        context.insert(project)

        let day1 = date(2026, 12, 19, hour: 9)
        let day2 = date(2026, 12, 20, hour: 9)
        let first = try HazardFlow.issue(
            for: makeCapture(capturedAt: day1, project: project, in: context),
            subcontractor: nil, deadline: nil, issuedBy: "王工",
            now: day1, calendar: fixedCalendar, in: context
        )
        let second = try HazardFlow.issue(
            for: makeCapture(capturedAt: day1, project: project, in: context),
            subcontractor: nil, deadline: nil, issuedBy: "王工",
            now: date(2026, 12, 19, hour: 17), calendar: fixedCalendar, in: context
        )
        let nextDay = try HazardFlow.issue(
            for: makeCapture(capturedAt: day2, project: project, in: context),
            subcontractor: nil, deadline: nil, issuedBy: "王工",
            now: day2, calendar: fixedCalendar, in: context
        )
        try context.save()

        XCTAssertEqual(first.number, "安字第 261219-01 号")
        XCTAssertEqual(second.number, "安字第 261219-02 号")
        XCTAssertEqual(nextDay.number, "安字第 261220-01 号", "跨日流水重排")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Hazard>()), 3)
    }

    /// 复查配对推荐：从磁盘库重新读取后，按「时间序 + 同检查项/同分包」给建议；
    /// 全中优先、签发前与回收站/他单挂接排除；挂接后推荐幂等可见。
    func testPairingSuggestionsAfterDiskReload() throws {
        let (directory, storeURL) = try makeTemporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let issuedAt = date(2026, 12, 19, hour: 10)
        var hazardId = ""
        var fullMatchId = ""
        var itemOnlyId = ""
        var subOnlyId = ""

        do {
            let container = try makeDiskContainer(storeURL: storeURL)
            let context = ModelContext(container)
            let project = Project(name: "厦沙高速")
            context.insert(project)
            let subcontractor = Subcontractor(name: "××劳务", workerCount: 80, project: project)
            context.insert(subcontractor)

            let before = makeCapture(
                capturedAt: issuedAt.addingTimeInterval(-60), project: project, in: context
            )
            let hazard = try HazardFlow.issue(
                for: before,
                subcontractor: subcontractor,
                content: "临边防护缺失",
                deadline: nil,
                issuedBy: "王工",
                now: issuedAt,
                calendar: fixedCalendar,
                in: context
            )
            hazardId = hazard.id

            let full = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 20, hour: 10),
                project: project,
                subcontractorID: subcontractor.id,
                in: context
            )
            fullMatchId = full.id
            let itemOnly = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 20, hour: 9),
                project: project,
                subcontractorID: "other-sub",
                in: context
            )
            itemOnlyId = itemOnly.id
            let subOnly = makeCapture(
                itemName: "其他检查项",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 19, hour: 18),
                project: project,
                subcontractorID: subcontractor.id,
                in: context
            )
            subOnlyId = subOnly.id
            // 签发前拍摄、回收站内、已挂其他隐患：均不得进建议。
            _ = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 18, hour: 10),
                project: project,
                subcontractorID: subcontractor.id,
                in: context
            )
            let trashed = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 20, hour: 11),
                project: project,
                subcontractorID: subcontractor.id,
                in: context
            )
            trashed.deletedAt = date(2026, 12, 20, hour: 12)
            let otherHazard = Hazard(number: "安字第 261219-02 号", content: "别的隐患", createdAt: issuedAt)
            context.insert(otherHazard)
            let attachedElsewhere = makeCapture(
                itemName: "临边防护缺失",
                categoryId: BuiltInCategory.rectifyAfter.rawValue,
                capturedAt: date(2026, 12, 20, hour: 12),
                project: project,
                subcontractorID: subcontractor.id,
                in: context
            )
            attachedElsewhere.hazardAfter = otherHazard
            try context.save()
        }

        // 重新打开磁盘库：从持久化数据做推荐，不依赖内存对象。
        let reopened = try makeDiskContainer(storeURL: storeURL)
        let context = ModelContext(reopened)
        let hazard = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first { $0.id == hazardId })
        let candidates = try context.fetch(FetchDescriptor<Capture>())

        let suggestions = HazardPairing.scoredSuggestions(for: hazard, candidates: candidates)
        XCTAssertEqual(suggestions.map(\.capture.id), [fullMatchId, subOnlyId, itemOnlyId],
                       "全中优先；同分按离签发更近者在前")
        XCTAssertTrue(suggestions[0].matchedItem && suggestions[0].matchedSubcontractor)
        XCTAssertTrue(suggestions[1].matchedSubcontractor && !suggestions[1].matchedItem)
        XCTAssertTrue(suggestions[2].matchedItem && !suggestions[2].matchedSubcontractor)

        // 挂接全中那张后重新保存重读：仍可见（幂等），且挂接关系持久化。
        let full = try XCTUnwrap(candidates.first { $0.id == fullMatchId })
        full.hazardAfter = hazard
        try context.save()

        let reopenedAgain = try makeDiskContainer(storeURL: storeURL)
        let contextAgain = ModelContext(reopenedAgain)
        let hazardAgain = try XCTUnwrap(try contextAgain.fetch(FetchDescriptor<Hazard>()).first { $0.id == hazardId })
        let capturesAgain = try contextAgain.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(
            HazardPairing.suggestAfterCaptures(for: hazardAgain, candidates: capturesAgain).map(\.id),
            [fullMatchId, subOnlyId, itemOnlyId],
            "已挂本单的仍在建议里（幂等），排序不变"
        )
        XCTAssertEqual(hazardAgain.afterCaptures.map(\.id), [fullMatchId])
    }

    /// 整改回复逐条项：空项与坏 JSON 如实降级，不崩不编造。
    func testReplyItemsEncodingAndCorruptPayloadFallback() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let hazard = Hazard(number: "安字第 261219-06 号", content: "模板支撑立杆间距超标")
        context.insert(hazard)

        XCTAssertEqual(hazard.replyItems, [], "未填回复逐条项为空数组")
        hazard.replyItems = ["已按方案加设立杆 6 根", "重新验收合格"]
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first)
        XCTAssertEqual(fetched.replyItems, ["已按方案加设立杆 6 根", "重新验收合格"])

        fetched.replyItemsRaw = Data("不是 JSON 数组".utf8)
        XCTAssertEqual(fetched.replyItems, [], "坏 JSON 如实当没有，不崩")
    }
}
