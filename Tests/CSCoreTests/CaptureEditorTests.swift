import XCTest
import SwiftData
@testable import CSCore

/// 备注与标签编辑的语义测试。
///
/// 守两条不变量：
/// 1. 改的是**索引类字段**（`note` / `tags`），快照（`itemName`、工程名/地点名快照）不动；
/// 2. 每次实际变更都写 `AuditLog`，无变化不写——否则审计表会被重复保存淹没。
@MainActor
final class CaptureEditorTests: XCTestCase {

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

    private func makeCapture(note: String? = nil) -> Capture {
        let capture = Capture(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼",
            lat: 31.2,
            lng: 121.4,
            note: note
        )
        context.insert(capture)
        return capture
    }

    // MARK: - 备注

    func testSetNoteUpdatesAndLogs() throws {
        let capture = makeCapture()
        let editor = CaptureEditor()

        XCTAssertTrue(editor.setNote("已整改", for: capture, in: context))
        try context.save()

        XCTAssertEqual(capture.note, "已整改")
        let log = try XCTUnwrap(capture.auditLogs.first { $0.action == .edit && $0.field == "note" })
        XCTAssertNil(log.fromValue, "原先没有备注，from 应为空")
        XCTAssertEqual(log.toValue, "已整改")
    }

    /// 同一内容再存一次不该产生新日志——用户点两次保存不该看到两条变更记录。
    func testSetSameNoteWritesNothing() throws {
        let capture = makeCapture(note: "已整改")
        let editor = CaptureEditor()

        XCTAssertFalse(editor.setNote("已整改", for: capture, in: context))
        XCTAssertTrue(capture.auditLogs.isEmpty)
    }

    /// 清空备注：空白串视为删除，落库为 nil 而不是空字符串。
    func testClearingNoteStoresNil() throws {
        let capture = makeCapture(note: "旧备注")
        let editor = CaptureEditor()

        XCTAssertTrue(editor.setNote("   ", for: capture, in: context))
        XCTAssertNil(capture.note)
        let log = try XCTUnwrap(capture.auditLogs.first { $0.field == "note" })
        XCTAssertEqual(log.fromValue, "旧备注")
        XCTAssertNil(log.toValue)
    }

    /// 备注可改，但烧进像素的检查项与快照不可改。
    func testEditingNoteNeverTouchesSnapshots() throws {
        let capture = makeCapture()
        CaptureEditor().setNote("新备注", for: capture, in: context)

        XCTAssertEqual(capture.itemName, "临边防护缺失")
        XCTAssertEqual(capture.projectNameSnapshot, "工地A")
        XCTAssertEqual(capture.siteNameSnapshot, "2#楼")
    }

    // MARK: - 标签

    func testSetTagsCreatesAndAttaches() throws {
        let capture = makeCapture()
        let editor = CaptureEditor()

        XCTAssertTrue(editor.setTags(["临边防护", "高处作业"], for: capture, in: context))
        try context.save()

        XCTAssertEqual(Set(capture.tags.map(\.name)), ["临边防护", "高处作业"])
        let log = try XCTUnwrap(capture.auditLogs.first { $0.field == "tags" })
        XCTAssertNil(log.fromValue)
        XCTAssertEqual(log.toValue, "临边防护,高处作业")
    }

    /// 同名标签必须复用，不能每次保存都新建一个——否则标签库会膨胀成同名垃圾。
    func testReusesExistingTagObjects() throws {
        let existing = Tag(name: "临边防护")
        context.insert(existing)
        let first = makeCapture()
        let second = makeCapture()
        let editor = CaptureEditor()

        editor.setTags(["临边防护"], for: first, in: context)
        editor.setTags(["临边防护"], for: second, in: context)
        try context.save()

        let allTags = try context.fetch(FetchDescriptor<Tag>())
        XCTAssertEqual(allTags.count, 1, "同名标签只应存在一份")
        XCTAssertEqual(first.tags.first?.id, allTags.first?.id)
        XCTAssertEqual(second.tags.first?.id, allTags.first?.id)
    }

    func testSetSameTagsWritesNothing() throws {
        let capture = makeCapture()
        let editor = CaptureEditor()
        editor.setTags(["临边防护"], for: capture, in: context)
        try context.save()
        let before = capture.auditLogs.count

        XCTAssertFalse(editor.setTags(["临边防护"], for: capture, in: context))
        XCTAssertEqual(capture.auditLogs.count, before, "无变化不应新增日志")
    }

    /// 空白与重复项要被清掉，标签不允许空名。
    func testTagsAreSanitized() throws {
        let capture = makeCapture()
        CaptureEditor().setTags(["  ", "临边防护", "临边防护", " 高处作业 "], for: capture, in: context)

        XCTAssertEqual(capture.tags.map(\.name).sorted(), ["临边防护", "高处作业"])
    }

    func testClearingTagsRemovesAll() throws {
        let capture = makeCapture()
        let editor = CaptureEditor()
        editor.setTags(["临边防护"], for: capture, in: context)
        try context.save()

        XCTAssertTrue(editor.setTags([], for: capture, in: context))
        XCTAssertTrue(capture.tags.isEmpty)
    }
}
