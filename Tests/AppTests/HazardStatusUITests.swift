import CSCore
import XCTest
@testable import ConstructionSafetyCamera

/// App 层隐患状态展示 / 栏目展示 / 拍摄草稿的纯函数契约（不依赖相机、真机、网络）。
@MainActor
final class HazardStatusUITests: XCTestCase {

    private var calendar: Calendar { Calendar.current }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)!
    }

    // MARK: - HazardStatusUI

    /// 五个状态的徽标文案固定。
    func testStatusLabels() {
        XCTAssertEqual(HazardStatusUI.label(.open), "未整改")
        XCTAssertEqual(HazardStatusUI.label(.pendingReview), "待复查")
        XCTAssertEqual(HazardStatusUI.label(.closed), "已闭环")
        XCTAssertEqual(HazardStatusUI.label(.overdue), "超期")
        XCTAssertEqual(HazardStatusUI.label(.major), "重大")
    }

    /// 开窗超期只在「未整改 / 待复查」且过时限时为真；终态与已标超期不重复报。
    func testIsOverdueNowOnlyForOpenAndPendingReview() {
        let deadline = date(2026, 12, 21, hour: 23, minute: 59, second: 59)
        let after = date(2026, 12, 22, hour: 0, minute: 0, second: 0)

        func hazard(_ status: HazardStatus, deadline: Date?) -> Hazard {
            Hazard(number: "安字第 261219-01 号", content: "临边防护缺失", deadline: deadline, status: status)
        }

        XCTAssertTrue(HazardStatusUI.isOverdueNow(hazard(.open, deadline: deadline), now: after))
        XCTAssertTrue(HazardStatusUI.isOverdueNow(hazard(.pendingReview, deadline: deadline), now: after))
        XCTAssertFalse(HazardStatusUI.isOverdueNow(hazard(.closed, deadline: deadline), now: after), "闭环终态不再报超期")
        XCTAssertFalse(HazardStatusUI.isOverdueNow(hazard(.overdue, deadline: deadline), now: after), "已标超期不重复报")
        XCTAssertFalse(HazardStatusUI.isOverdueNow(hazard(.major, deadline: deadline), now: after), "重大按重大流程走")
        XCTAssertFalse(HazardStatusUI.isOverdueNow(hazard(.open, deadline: nil), now: after), "无时限不判超期")
        XCTAssertFalse(
            HazardStatusUI.isOverdueNow(hazard(.open, deadline: deadline), now: deadline),
            "恰在时限点不判超期（含当日）"
        )
        XCTAssertFalse(
            HazardStatusUI.isOverdueNow(hazard(.open, deadline: deadline), now: date(2026, 12, 21, hour: 12)),
            "时限未到不判超期"
        )
    }

    /// 时限展示文案：无限期如实写「不限期」；有期写「限于 M月D日」。
    func testDeadlineText() {
        XCTAssertEqual(HazardStatusUI.deadlineText(nil), "不限期")
        XCTAssertEqual(HazardStatusUI.deadlineText(date(2026, 12, 21, hour: 10)), "限于 12月21日")
    }

    // MARK: - CaptureDraft

    /// 水印状态大字：有工程名写「施工中」，空白工程名如实降级「未命名工程」。
    func testCaptureDraftStatusTitle() {
        let named = CaptureDraft(
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "基坑巡检",
            projectName: "厦沙高速",
            siteName: "2#楼",
            inspectorName: "王工"
        )
        XCTAssertEqual(named.statusTitle, "施工中")

        let blank = CaptureDraft(
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "",
            projectName: "   ",
            siteName: "",
            inspectorName: "王工"
        )
        XCTAssertEqual(blank.statusTitle, "未命名工程", "空白工程名不得冒充施工中")
    }

    /// 草稿默认口径：来源为相机实拍、未指派分包商、进归档。
    func testCaptureDraftDefaults() {
        let draft = CaptureDraft(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectName: "厦沙高速",
            siteName: "2#楼",
            inspectorName: "王工"
        )
        XCTAssertEqual(draft.provenance, .camera)
        XCTAssertNil(draft.subcontractorID)
        XCTAssertTrue(draft.isArchived)
    }

    // MARK: - CategoryDisplay

    /// 内置九栏目兜底：中文名 / 图标 / 默认栏目 / 语义钉死 id。
    func testCategoryDisplayBuiltInFallback() {
        XCTAssertEqual(CategoryDisplay.ordered.count, 9, "内置九栏目")
        XCTAssertEqual(CategoryDisplay.default, .dailyPatrol)
        XCTAssertEqual(CategoryDisplay.name(for: BuiltInCategory.hazard.rawValue), "隐患记录")
        XCTAssertEqual(CategoryDisplay.name(for: BuiltInCategory.rectifyBefore.rawValue), "整改前")
        XCTAssertEqual(CategoryDisplay.name(for: "unknown-category"), "unknown-category", "未知 id 原样返回不编造")
        XCTAssertEqual(CategoryDisplay.symbol(for: BuiltInCategory.hazard.rawValue), "exclamationmark.triangle.fill")
        XCTAssertEqual(CategoryDisplay.symbol(for: "unknown-category"), "camera.viewfinder", "自定义栏目用通用图标")
        XCTAssertTrue(CategoryDisplay.isHazard(BuiltInCategory.hazard.rawValue))
        XCTAssertFalse(CategoryDisplay.isHazard(BuiltInCategory.rectifyAfter.rawValue))
        XCTAssertEqual(Set(CategoryDisplay.pinnedSemanticIds), ["hazard", "rectify_before", "rectify_after"])
    }

    /// 库内实体优先：用户改过名的栏目，界面读到的就是新名；库空退回内置九栏。
    func testCategoryDisplayEntityFirstAndEmptyFallback() {
        let renamed = CSCore.Category(id: BuiltInCategory.hazard.rawValue, name: "安全隐患（自定义）", sortOrder: 2)
        let custom = CSCore.Category(id: "custom-1", name: "夜间巡查", sortOrder: 9)

        XCTAssertEqual(CategoryDisplay.entries(from: []).count, 9, "库空退回内置九栏")
        let entries = CategoryDisplay.entries(from: [renamed, custom])
        XCTAssertEqual(entries.map(\.id), [BuiltInCategory.hazard.rawValue, "custom-1"])
        XCTAssertEqual(entries[0].name, "安全隐患（自定义）", "实体改名后展示名跟随实体")
        XCTAssertEqual(entries[0].symbolName, "exclamationmark.triangle.fill", "内置 id 仍用专属图标")
        XCTAssertEqual(entries[1].symbolName, "camera.viewfinder", "自定义栏目用通用图标")

        XCTAssertEqual(CategoryDisplay.name(for: BuiltInCategory.hazard.rawValue, in: [renamed]), "安全隐患（自定义）")
        XCTAssertEqual(CategoryDisplay.name(for: BuiltInCategory.dailyPatrol.rawValue, in: [renamed]), "日常巡检")
    }

    // MARK: - CSFormat

    /// 日期/时长格式：月日无前导零；时长按 mm:ss 截断并夹紧负数。
    func testCSFormatMonthDayAndDuration() {
        XCTAssertEqual(CSFormat.monthDay(date(2026, 12, 21, hour: 10)), "12月21日")
        XCTAssertEqual(CSFormat.monthDay(date(2026, 1, 5, hour: 10)), "1月5日")
        XCTAssertEqual(CSFormat.duration(0), "00:00")
        XCTAssertEqual(CSFormat.duration(47), "00:47")
        XCTAssertEqual(CSFormat.duration(84), "01:24")
        XCTAssertEqual(CSFormat.duration(3661), "61:01")
        XCTAssertEqual(CSFormat.duration(-5), "00:00", "负时长夹回 00:00")
    }
}
