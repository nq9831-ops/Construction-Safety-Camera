import XCTest
@testable import CSCore

final class TrashPolicyTests: XCTestCase {

    /// 固定时区与日历，避免测试在不同机器上随系统时区漂移。
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    override func setUp() {
        super.setUp()
        XCTAssertEqual(TrashPolicy.retentionDays, 30, "保留期与系统图库一致，改动需同步文档")
    }

    func testPurgeDeadlineIsThirtyNaturalDaysLater() {
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let deadline = TrashPolicy.purgeDeadline(for: deletedAt, calendar: calendar)
        let days = calendar.dateComponents([.day], from: deletedAt, to: deadline).day
        XCTAssertEqual(days, 30)
    }

    /// 边界必须实测：第 29 天还能恢复，第 30 天就该清掉。
    func testExpiryBoundary() {
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let deadline = TrashPolicy.purgeDeadline(for: deletedAt, calendar: calendar)

        XCTAssertFalse(
            TrashPolicy.isExpired(deletedAt: deletedAt, now: deadline.addingTimeInterval(-1), calendar: calendar),
            "截止前一秒仍可恢复"
        )
        XCTAssertTrue(
            TrashPolicy.isExpired(deletedAt: deletedAt, now: deadline, calendar: calendar),
            "到达截止时刻即过期"
        )
    }

    func testRemainingDaysRightAfterDeletionIsFullWindow() {
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_000)
        XCTAssertEqual(
            TrashPolicy.remainingDays(deletedAt: deletedAt, now: deletedAt, calendar: calendar),
            30
        )
    }

    /// 不足一天要显示 1 而不是 0——0 会被读成「已过期」，而记录其实还在。
    func testRemainingDaysRoundsPartialDayUpToOne() {
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let deadline = TrashPolicy.purgeDeadline(for: deletedAt, calendar: calendar)
        let almostGone = deadline.addingTimeInterval(-60)
        XCTAssertEqual(
            TrashPolicy.remainingDays(deletedAt: deletedAt, now: almostGone, calendar: calendar),
            1
        )
    }

    func testRemainingDaysIsZeroOnceExpired() {
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let deadline = TrashPolicy.purgeDeadline(for: deletedAt, calendar: calendar)
        XCTAssertEqual(
            TrashPolicy.remainingDays(deletedAt: deletedAt, now: deadline.addingTimeInterval(86_400), calendar: calendar),
            0
        )
    }
}
