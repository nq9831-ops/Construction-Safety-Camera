import XCTest
import SwiftData
@testable import CSCore

/// 「待归档」的语义测试。
///
/// 要守住的不变量：
/// 1. 存量记录（`isArchived` 默认 `true`）不能被误判成待归档。
/// 2. 归档/退回都留 `AuditLog`——否则事后说不清这条什么时候被确认的。
/// 3. 没有实际变化时不写日志（否则审计表被无效记录淹没）。
@MainActor
final class CaptureArchiverTests: XCTestCase {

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

    private func makeCapture(isArchived: Bool = true) -> Capture {
        let capture = Capture(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼",
            lat: 31.2,
            lng: 121.4,
            isArchived: isArchived
        )
        context.insert(capture)
        return capture
    }

    /// 不传 `isArchived` 时默认是已归档——存量数据的语义不能被改动带偏。
    func testDefaultIsArchived() {
        let capture = makeCapture()
        XCTAssertTrue(capture.isArchived)
    }

    func testArchiveFlipsFlagAndLogs() {
        let capture = makeCapture(isArchived: false)
        let archiver = CaptureArchiver()

        let changed = archiver.archive(capture, in: context)

        XCTAssertEqual(changed, 1)
        XCTAssertTrue(capture.isArchived)
        XCTAssertEqual(capture.auditLogs.count, 1, "归档必须留痕")
        XCTAssertEqual(capture.auditLogs.first?.action, .archive)
    }

    /// 已经是归档态的不再重复写日志。
    func testArchiveSkipsAlreadyArchived() {
        let capture = makeCapture(isArchived: true)
        let archiver = CaptureArchiver()

        let changed = archiver.archive(capture, in: context)

        XCTAssertEqual(changed, 0)
        XCTAssertTrue(capture.auditLogs.isEmpty)
    }

    func testBatchArchiveCountsOnlyPending() {
        let pending1 = makeCapture(isArchived: false)
        let pending2 = makeCapture(isArchived: false)
        let archived = makeCapture(isArchived: true)
        let archiver = CaptureArchiver()

        let changed = archiver.archive([pending1, pending2, archived], in: context)

        XCTAssertEqual(changed, 2, "只应计入两条待归档")
        XCTAssertTrue(pending1.isArchived)
        XCTAssertTrue(pending2.isArchived)
        XCTAssertTrue(archived.isArchived)
        XCTAssertTrue(archived.auditLogs.isEmpty)
    }

    /// 误归档的补救路径。
    func testUnarchiveFlipsBackAndLogs() {
        let capture = makeCapture(isArchived: true)
        let archiver = CaptureArchiver()

        let changed = archiver.unarchive(capture, in: context)

        XCTAssertEqual(changed, 1)
        XCTAssertFalse(capture.isArchived)
        XCTAssertEqual(capture.auditLogs.count, 1)
    }
}
