import XCTest
@testable import CSCore

/// 合规日历：固定时刻的 epoch 契约、倒计时的整天数口径、文案形制。
final class ComplianceCalendarTests: XCTestCase {

    /// 固定 +08:00 时区的历法：日期文本与天数都可复现。
    private var shanghaiCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        return shanghaiCalendar.date(from: components)!
    }

    // MARK: - 生效时刻契约

    /// 建质规〔2025〕3号 施行日 = 2026-03-26（UTC+8 零点）。
    /// 该日起为现行标准、91号文废止——常量写错一天，倒计时与「现行」判定都会歪。
    func testStaffingRule2025EffectiveDate() throws {
        let formatter = DateFormatter()
        formatter.calendar = shanghaiCalendar
        formatter.timeZone = shanghaiCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let text = formatter.string(from: ComplianceCalendar.staffingRule2025EffectiveDate)
        XCTAssertEqual(text, "2026-03-26")
    }

    /// 国令 853 号施行日 = 2027-01-01（UTC+8 零点）。
    func testStateOrder853EffectiveDate() throws {
        let formatter = DateFormatter()
        formatter.calendar = shanghaiCalendar
        formatter.timeZone = shanghaiCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let text = formatter.string(from: ComplianceCalendar.stateOrder853EffectiveDate)
        XCTAssertEqual(text, "2027-01-01")
    }

    // MARK: - 倒计时口径

    /// 0 点对 0 点数整天：2026-12-19 → 2027-01-01 = 13 天。
    func testDaysUntilCrossYear() {
        let today = date(2026, 12, 19)
        XCTAssertEqual(
            ComplianceCalendar.daysUntil(
                target: ComplianceCalendar.stateOrder853EffectiveDate,
                today: today,
                calendar: shanghaiCalendar
            ),
            13
        )
    }

    /// 当天算 0 天；目标日次日起为负（已施行）。
    func testDaysUntilBoundaries() {
        let target = ComplianceCalendar.stateOrder853EffectiveDate
        XCTAssertEqual(ComplianceCalendar.daysUntil(target: target, today: date(2027, 1, 1), calendar: shanghaiCalendar), 0, "施行当日 = 0 天")
        XCTAssertEqual(ComplianceCalendar.daysUntil(target: target, today: date(2026, 12, 31), calendar: shanghaiCalendar), 1, "施行前夜 = 1 天")
        XCTAssertEqual(ComplianceCalendar.daysUntil(target: target, today: date(2027, 1, 2), calendar: shanghaiCalendar), -1)
    }

    /// 时段不敏感：同一天的任何时刻倒计时相同（0 点对 0 点口径）。
    func testDaysUntilTimeOfDayAgnostic() {
        let target = ComplianceCalendar.stateOrder853EffectiveDate
        let morning = date(2026, 12, 19, hour: 8)
        let night = date(2026, 12, 19, hour: 23)
        XCTAssertEqual(
            ComplianceCalendar.daysUntil(target: target, today: morning, calendar: shanghaiCalendar),
            ComplianceCalendar.daysUntil(target: target, today: night, calendar: shanghaiCalendar)
        )
    }

    // MARK: - 条目与文案

    /// 死线前：已生效条目在前、853 倒计时在后，subtitle 形制与 roadmap 卡片一致。
    func testEntriesBeforeDeadline() {
        let entries = ComplianceCalendar.entries(today: date(2026, 12, 19), calendar: shanghaiCalendar)
        XCTAssertEqual(entries.count, 2)

        XCTAssertEqual(entries[0].title, "建质规〔2025〕3号")
        XCTAssertEqual(entries[0].subtitle, "已生效（2026-03-26）·现行标准")
        XCTAssertEqual(entries[0].kind, .inForce)
        XCTAssertNil(entries[0].daysRemaining, "已生效无倒计时")

        XCTAssertEqual(entries[1].title, "国令 853 号")
        XCTAssertEqual(entries[1].subtitle, "施行倒计时 13 天（2027-01-01）")
        XCTAssertEqual(entries[1].kind, .countdown)
        XCTAssertEqual(entries[1].daysRemaining, 13)
    }

    /// 倒计时文案：当天 / 前一天 / 已施行三种形制。
    func testCountdownSubtitleForms() {
        XCTAssertEqual(ComplianceCalendar.countdownSubtitle(days: 1), "施行倒计时 1 天（2027-01-01）")
        XCTAssertEqual(ComplianceCalendar.countdownSubtitle(days: 0), "今日施行（2027-01-01）·现行标准")
        XCTAssertEqual(ComplianceCalendar.countdownSubtitle(days: -3), "已施行（2027-01-01）·现行标准")
    }

    /// 死线过后：853 号切为「已施行·现行标准」，daysRemaining 撤下（不展示负数）。
    func testEntriesAfterDeadline() {
        let entries = ComplianceCalendar.entries(today: date(2027, 1, 15), calendar: shanghaiCalendar)
        XCTAssertEqual(entries[1].subtitle, "已施行（2027-01-01）·现行标准")
        XCTAssertEqual(entries[1].kind, .past)
        XCTAssertNil(entries[1].daysRemaining)
    }
}
