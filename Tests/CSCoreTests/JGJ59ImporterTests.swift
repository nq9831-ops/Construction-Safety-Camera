import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class JGJ59ImporterTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    /// 模板数据自检：十大分项、满分合计 100、分项表名共 19。
    func testTemplateDataShape() {
        XCTAssertEqual(JGJ59Template.sections.count, 10)
        XCTAssertEqual(JGJ59Template.totalScore, 100, "汇总表满分必须 100")
        XCTAssertEqual(JGJ59Template.subSectionCount, 19, "19 张分项检查评分表")

        // 分值契约（批次 D 评分汇总表按此出表）
        let scores = Dictionary(
            uniqueKeysWithValues: JGJ59Template.sections.map { ($0.name, $0.maxScore) }
        )
        XCTAssertEqual(scores["安全管理"], 10)
        XCTAssertEqual(scores["文明施工"], 15)
        XCTAssertEqual(scores["脚手架"], 10)
        XCTAssertEqual(scores["基坑"], 10)
        XCTAssertEqual(scores["模板支架"], 10)
        XCTAssertEqual(scores["高处作业"], 10)
        XCTAssertEqual(scores["施工用电"], 10)
        XCTAssertEqual(scores["物料提升与施工升降机"], 10)
        XCTAssertEqual(scores["塔吊与起重吊装"], 10)
        XCTAssertEqual(scores["施工机具"], 5)

        // 分项栏目 id 以 jgj59_ 前缀落库，不得与内置九栏撞
        let ids = JGJ59Template.sections.map { JGJ59Template.categoryId(for: $0) }
        XCTAssertEqual(Set(ids).count, 10, "分项 id 不得撞车")
        for id in ids {
            XCTAssertTrue(id.hasPrefix("jgj59_"))
            XCTAssertFalse(CategoryCatalog.builtInIds.contains(id), "不得顶替内置栏目 id")
        }
    }

    /// 首次导入：十大分项栏目 + 19 条分项表词条，栏目排在内置九栏之后。
    func testFirstImportCreatesCategoriesAndChecklistItems() throws {
        // 预置内置九栏：导入的栏目 sortOrder 必须排在它们后面。
        CategoryCatalog.seedBuiltIns(in: context)
        try context.save()

        let inserted = JGJ59Importer.importTemplate(in: context)
        try context.save()
        XCTAssertEqual(inserted, 10 + 19, "10 个分项栏目 + 19 条分项表词条")

        let rows = try context.fetch(FetchDescriptor<CSCore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        let jgj59Rows = rows.filter { $0.id.hasPrefix("jgj59_") }
        XCTAssertEqual(jgj59Rows.count, 10)
        XCTAssertEqual(jgj59Rows.first?.sortOrder, JGJ59Template.sortOrderBase, "排在内置九栏之后")
        XCTAssertEqual(
            jgj59Rows.map(\.name),
            JGJ59Template.sections.map(\.name),
            "栏目名与分项名逐一对应"
        )

        let items = try context.fetch(FetchDescriptor<ChecklistItem>())
            .filter { $0.isBuiltIn && $0.categoryId.hasPrefix("jgj59_") }
        XCTAssertEqual(items.count, 19, "分项表名进词库")
        // 每条词条都挂在真实存在的分项栏目下
        let categoryIds = Set(jgj59Rows.map(\.id))
        for item in items {
            XCTAssertTrue(categoryIds.contains(item.categoryId), "词条 \(item.name) 挂在有效分项栏目下")
        }
    }

    /// 幂等：重复导入不产生重复行。
    func testRepeatedImportAddsNoRows() throws {
        CategoryCatalog.seedBuiltIns(in: context)
        XCTAssertEqual(JGJ59Importer.importTemplate(in: context), 29)
        try context.save()
        XCTAssertEqual(JGJ59Importer.importTemplate(in: context), 0, "第二次导入零新增")
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CSCore.Category>()), 9 + 10)
        let jgj59Items = try context.fetch(FetchDescriptor<ChecklistItem>())
            .filter { $0.isBuiltIn && $0.categoryId.hasPrefix("jgj59_") }
        XCTAssertEqual(jgj59Items.count, 19)
    }

    /// 不改写已存在行：用户改过分项栏目名后重复导入，改名保留。
    func testImportDoesNotOverwriteRenamedRows() throws {
        context.insert(Category(id: "jgj59_safety_management", name: "安全台账（自定义）", sortOrder: 50))
        try context.save()

        XCTAssertEqual(JGJ59Importer.importTemplate(in: context), 9 + 19, "已有栏目跳过，只补 9 栏+19 词条")
        try context.save()

        let renamed = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CSCore.Category>(predicate: #Predicate { $0.id == "jgj59_safety_management" })).first
        )
        XCTAssertEqual(renamed.name, "安全台账（自定义）", "用户改名不被导入覆盖")
        XCTAssertEqual(renamed.sortOrder, 50)
    }
}
