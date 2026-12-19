import XCTest
@testable import CSCore

final class BackupHealthTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    /// 固定基准时刻：2026-12-19 10:00（UTC+8）。
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10))!
    }

    private func daysAgo(_ days: Int) -> Date {
        calendar.date(byAdding: .day, value: -days, to: now)!
    }

    private func evaluate(
        lastSuccessAt: Date? = nil,
        lastError: String? = nil,
        autoBackupEnabled: Bool = true,
        isConnected: Bool = true,
        hasBackupPassword: Bool = true
    ) -> BackupHealthReport {
        BackupHealth.evaluate(
            BackupHealthInput(
                lastSuccessAt: lastSuccessAt,
                lastError: lastError,
                autoBackupEnabled: autoBackupEnabled,
                isConnected: isConnected,
                hasBackupPassword: hasBackupPassword,
                now: now
            ),
            calendar: calendar
        )
    }

    // MARK: 状态与边界

    func testHealthyWithinOneDay() {
        let today = evaluate(lastSuccessAt: daysAgo(0))
        XCTAssertEqual(today.status, .healthy)
        XCTAssertEqual(today.severity, .normal)
        XCTAssertEqual(today.daysSinceLastSuccess, 0)
        XCTAssertEqual(today.lastSuccessText, "距上次成功备份 0 天")
        XCTAssertFalse(today.shouldShowBanner, "正常状态不打扰")
        XCTAssertTrue(today.isHealthy)

        let yesterday = evaluate(lastSuccessAt: daysAgo(1))
        XCTAssertEqual(yesterday.status, .healthy)
        XCTAssertEqual(yesterday.daysSinceLastSuccess, 1)
    }

    func testReminderBoundaryTwoToSixDays() {
        let day2 = evaluate(lastSuccessAt: daysAgo(2))
        XCTAssertEqual(day2.status, .reminder)
        XCTAssertEqual(day2.severity, .warning)
        XCTAssertEqual(day2.title, "距上次成功备份 2 天")
        XCTAssertTrue(day2.shouldShowBanner)

        let day6 = evaluate(lastSuccessAt: daysAgo(6))
        XCTAssertEqual(day6.status, .reminder)
        XCTAssertEqual(day6.daysSinceLastSuccess, 6)
    }

    func testWarningBoundarySevenToTwentyNineDays() {
        let day7 = evaluate(lastSuccessAt: daysAgo(7))
        XCTAssertEqual(day7.status, .warning)
        XCTAssertEqual(day7.severity, .critical)
        XCTAssertEqual(day7.title, "距上次成功备份 7 天")
        XCTAssertTrue(day7.message.contains("7"))

        let day29 = evaluate(lastSuccessAt: daysAgo(29))
        XCTAssertEqual(day29.status, .warning)
        XCTAssertEqual(day29.daysSinceLastSuccess, 29)
    }

    func testExpiredFromThirtyDays() {
        let day30 = evaluate(lastSuccessAt: daysAgo(30))
        XCTAssertEqual(day30.status, .expired)
        XCTAssertEqual(day30.severity, .critical)
        XCTAssertEqual(day30.title, "距上次成功备份 30 天")
        XCTAssertTrue(day30.message.contains("30"))

        let day365 = evaluate(lastSuccessAt: daysAgo(365))
        XCTAssertEqual(day365.status, .expired)
        XCTAssertEqual(day365.daysSinceLastSuccess, 365)
        XCTAssertEqual(day365.lastSuccessText, "距上次成功备份 365 天")
    }

    func testNeverBackedUp() {
        let report = evaluate(lastSuccessAt: nil)
        XCTAssertEqual(report.status, .neverBackedUp)
        XCTAssertNil(report.daysSinceLastSuccess)
        XCTAssertEqual(report.lastSuccessText, "从未成功备份")
        XCTAssertEqual(report.severity, .warning)
        XCTAssertTrue(report.shouldShowBanner)
    }

    func testFailedTakesPrecedenceOverDays() {
        let report = evaluate(lastSuccessAt: daysAgo(0), lastError: "备份失败：磁盘已满")
        XCTAssertEqual(report.status, .failed)
        XCTAssertEqual(report.severity, .critical)
        XCTAssertEqual(report.title, "上次备份失败")
        XCTAssertTrue(report.message.contains("磁盘已满"))
        XCTAssertTrue(report.message.contains("距上次成功备份 0 天"))

        let neverSucceeded = evaluate(lastSuccessAt: nil, lastError: "未设置备份密码")
        XCTAssertEqual(neverSucceeded.status, .failed)
        XCTAssertTrue(neverSucceeded.message.contains("从未成功备份"))
    }

    func testBlankErrorIsNotFailure() {
        let report = evaluate(lastSuccessAt: daysAgo(0), lastError: "   \n ")
        XCTAssertEqual(report.status, .healthy)
    }

    func testNotEnabledWhenSwitchOffOrPrerequisitesMissing() {
        let off = evaluate(lastSuccessAt: daysAgo(0), autoBackupEnabled: false)
        XCTAssertEqual(off.status, .notEnabled)
        XCTAssertEqual(off.severity, .info)
        XCTAssertEqual(off.title, "自动备份未开启")
        XCTAssertTrue(off.shouldShowBanner)
        XCTAssertTrue(off.message.contains("开启自动备份"))

        let disconnected = evaluate(lastSuccessAt: nil, isConnected: false)
        XCTAssertEqual(disconnected.status, .notEnabled)
        XCTAssertTrue(disconnected.message.contains("连接备份文件夹"))

        let noPassword = evaluate(lastSuccessAt: nil, hasBackupPassword: false)
        XCTAssertEqual(noPassword.status, .notEnabled)
        XCTAssertTrue(noPassword.message.contains("设置备份密码"))

        let neither = evaluate(lastSuccessAt: nil, isConnected: false, hasBackupPassword: false)
        XCTAssertTrue(neither.message.contains("连接备份文件夹并设置备份密码"))
    }

    func testNotEnabledTakesPrecedenceOverError() {
        let report = evaluate(lastSuccessAt: nil, lastError: "旧错误", autoBackupEnabled: false)
        XCTAssertEqual(report.status, .notEnabled)
    }

    // MARK: 天数与文案

    func testDaysSinceUsesCalendarDayBoundary() {
        // 昨天 23:59 到 今天 00:01：跨过自然日边界，按整天算 1 天。
        let lateYesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 59))!
        let earlyToday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 0, minute: 1))!
        XCTAssertEqual(BackupHealth.daysSince(lateYesterday, now: earlyToday, calendar: calendar), 1)
        // 时钟回拨（now 早于 last）按 0 处理。
        XCTAssertEqual(BackupHealth.daysSince(earlyToday, now: lateYesterday, calendar: calendar), 0)
    }

    func testLastSuccessText() {
        XCTAssertEqual(BackupHealth.lastSuccessText(days: nil), "从未成功备份")
        XCTAssertEqual(BackupHealth.lastSuccessText(days: 0), "距上次成功备份 0 天")
        XCTAssertEqual(BackupHealth.lastSuccessText(days: 12), "距上次成功备份 12 天")
    }

    func testThresholdConstants() {
        XCTAssertEqual(BackupHealth.reminderAfterDays, 2)
        XCTAssertEqual(BackupHealth.warningAfterDays, 7)
        XCTAssertEqual(BackupHealth.expiredAfterDays, 30)
    }
}

final class AutoBackupPolicyTests: XCTestCase {

    func testTaskIdentifierMatchesBundleConvention() {
        XCTAssertEqual(
            AutoBackupPolicy.taskIdentifier,
            "com.nq9831.ConstructionSafetyCamera.autobackup"
        )
        XCTAssertTrue(AutoBackupPolicy.requiresExternalPower)
    }

    func testShouldScheduleRequiresAllThreePrerequisites() {
        XCTAssertTrue(AutoBackupPolicy.shouldSchedule(
            autoBackupEnabled: true, isConnected: true, hasBackupPassword: true
        ))
        XCTAssertFalse(AutoBackupPolicy.shouldSchedule(
            autoBackupEnabled: false, isConnected: true, hasBackupPassword: true
        ))
        XCTAssertFalse(AutoBackupPolicy.shouldSchedule(
            autoBackupEnabled: true, isConnected: false, hasBackupPassword: true
        ))
        XCTAssertFalse(AutoBackupPolicy.shouldSchedule(
            autoBackupEnabled: true, isConnected: true, hasBackupPassword: false
        ))
    }

    func testShouldRunRequiresPowerAndNotLowPowerMode() {
        XCTAssertTrue(AutoBackupPolicy.shouldRun(
            autoBackupEnabled: true, isConnected: true, hasBackupPassword: true,
            isOnExternalPower: true, isLowPowerMode: false
        ))
        XCTAssertFalse(AutoBackupPolicy.shouldRun(
            autoBackupEnabled: true, isConnected: true, hasBackupPassword: true,
            isOnExternalPower: false, isLowPowerMode: false
        ), "未充电不执行")
        XCTAssertFalse(AutoBackupPolicy.shouldRun(
            autoBackupEnabled: true, isConnected: true, hasBackupPassword: true,
            isOnExternalPower: true, isLowPowerMode: true
        ), "低电量模式不执行")
        XCTAssertFalse(AutoBackupPolicy.shouldRun(
            autoBackupEnabled: false, isConnected: true, hasBackupPassword: true,
            isOnExternalPower: true, isLowPowerMode: false
        ))
        XCTAssertFalse(AutoBackupPolicy.shouldRun(
            autoBackupEnabled: true, isConnected: false, hasBackupPassword: true,
            isOnExternalPower: true, isLowPowerMode: false
        ))
    }

    func testEarliestBeginDateIsFifteenMinutesLater() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AutoBackupPolicy.earliestBeginDate(after: base), base.addingTimeInterval(15 * 60))
    }
}

final class StorageAuditTests: XCTestCase {

    private var sandbox: URL!
    private var documents: URL!
    private var caches: URL!
    private var temporary: URL!
    private var applicationSupport: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("StorageAuditTests-\(UUID().uuidString)", isDirectory: true)
        documents = sandbox.appendingPathComponent("Documents", isDirectory: true)
        caches = sandbox.appendingPathComponent("Caches", isDirectory: true)
        temporary = sandbox.appendingPathComponent("tmp", isDirectory: true)
        applicationSupport = sandbox.appendingPathComponent("Application Support", isDirectory: true)
        for dir in [documents!, caches!, temporary!, applicationSupport!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let sandbox {
            try? FileManager.default.removeItem(at: sandbox)
        }
        try super.tearDownWithError()
    }

    private func write(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(repeating: 0xAB, count: bytes).write(to: url)
    }

    func testMeasureClassifiesExistingDirectoryLayout() throws {
        // Documents：原图 / 水印图 / 视频 / 其他。
        try write(100, to: documents.appendingPathComponent("Photos/original/cap1.enc"))
        try write(30, to: documents.appendingPathComponent("Photos/original/cap2.enc"))
        try write(50, to: documents.appendingPathComponent("Photos/watermarked/cap1.enc"))
        try write(200, to: documents.appendingPathComponent("Videos/cap3.enc"))
        try write(10, to: documents.appendingPathComponent("misc.txt"))
        // Caches：缩略图 / 地图瓦片（其他）。
        try write(20, to: caches.appendingPathComponent("thumbs/p1@320.jpg"))
        try write(25, to: caches.appendingPathComponent("thumbs/p2@320.jpg"))
        try write(5, to: caches.appendingPathComponent("maptiles/tile.png"))
        // Application Support：数据库主文件与 -wal / -shm。
        try write(300, to: applicationSupport.appendingPathComponent("default.store"))
        try write(40, to: applicationSupport.appendingPathComponent("default.store-wal"))
        try write(8, to: applicationSupport.appendingPathComponent("default.store-shm"))
        // tmp：导出包与临时文件。
        try write(70, to: temporary.appendingPathComponent("Export-ABC/report.pdf"))
        try write(15, to: temporary.appendingPathComponent("playback.mov"))

        let report = StorageAudit.measure(
            documents: documents,
            caches: caches,
            temporary: temporary,
            applicationSupport: applicationSupport
        )

        XCTAssertEqual(report.originalsBytes, 130)
        XCTAssertEqual(report.watermarkedBytes, 50)
        XCTAssertEqual(report.videosBytes, 200)
        XCTAssertEqual(report.thumbnailsBytes, 45)
        XCTAssertEqual(report.databaseBytes, 348)
        XCTAssertEqual(report.exportCacheBytes, 85)
        XCTAssertEqual(report.otherBytes, 15, "Documents 杂项 10 + 地图瓦片 5")
        XCTAssertEqual(report.totalBytes, 130 + 50 + 200 + 45 + 348 + 85 + 15)
        XCTAssertEqual(report.lines.count, StorageCategory.allCases.count)
        XCTAssertEqual(report.bytes(for: .originals), 130)
        XCTAssertEqual(report.nonEmptyLines.count, StorageCategory.allCases.count)
    }

    func testMeasureIsReadOnlyAndMissingDirectoriesAreZero() throws {
        try write(42, to: documents.appendingPathComponent("Photos/original/keep.enc"))
        let before = try FileManager.default.contentsOfDirectory(atPath: documents.appendingPathComponent("Photos/original").path)
        let missing = sandbox.appendingPathComponent("does-not-exist", isDirectory: true)

        let report = StorageAudit.measure(
            documents: documents,
            caches: missing,
            temporary: missing,
            applicationSupport: missing
        )

        XCTAssertEqual(report.originalsBytes, 42)
        XCTAssertEqual(report.totalBytes, 42)
        XCTAssertEqual(report.nonEmptyLines.map(\.category), [.originals])
        let after = try FileManager.default.contentsOfDirectory(atPath: documents.appendingPathComponent("Photos/original").path)
        XCTAssertEqual(before, after, "只读统计，不清理任何文件")
    }

    func testEmptyReportHasZeroTotal() {
        let empty = StorageAudit.measure(
            documents: sandbox.appendingPathComponent("none"),
            caches: sandbox.appendingPathComponent("none"),
            temporary: sandbox.appendingPathComponent("none"),
            applicationSupport: sandbox.appendingPathComponent("none")
        )
        XCTAssertEqual(empty.totalBytes, 0)
        XCTAssertTrue(empty.nonEmptyLines.isEmpty)
    }

    func testOriginalNoteStatesEvidenceNotAutoCleaned() {
        XCTAssertTrue(StorageCategory.originals.note.contains("证据"))
        XCTAssertTrue(StorageCategory.originals.note.contains("不默认清理"))
    }

    func testFormattedBytes() {
        XCTAssertEqual(StorageAudit.formattedBytes(0), "0 B")
        XCTAssertEqual(StorageAudit.formattedBytes(512), "512 B")
        XCTAssertEqual(StorageAudit.formattedBytes(1024), "1.0 KB")
        XCTAssertEqual(StorageAudit.formattedBytes(1536), "1.5 KB")
        XCTAssertEqual(StorageAudit.formattedBytes(1024 * 1024), "1.0 MB")
        XCTAssertEqual(StorageAudit.formattedBytes(3 * 1024 * 1024 + 512 * 1024), "3.5 MB")
        XCTAssertEqual(StorageAudit.formattedBytes(1024 * 1024 * 1024), "1.00 GB")
        XCTAssertEqual(StorageAudit.formattedBytes(-1), "0 B")
    }
}
