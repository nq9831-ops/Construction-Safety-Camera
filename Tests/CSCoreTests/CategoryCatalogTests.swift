import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class CategoryCatalogTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    /// 空库首播：内置九栏全落库，id 用 enum raw 值，顺序与 enum 一致。
    func testFirstSeedInsertsAllNine() throws {
        let inserted = CategoryCatalog.seedBuiltIns(in: context)
        try context.save()
        XCTAssertEqual(inserted, 9)
        let rows = try context.fetch(FetchDescriptor<CSCore.Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        XCTAssertEqual(rows.map(\.id), BuiltInCategory.allCases.map(\.rawValue), "id 契约：库内 id 与 enum raw 逐一对应")
        XCTAssertEqual(rows.map(\.sortOrder), Array(0..<9))
        XCTAssertEqual(Set(rows.map(\.name)), Set(BuiltInCategory.allCases.map(\.defaultName)))
    }

    /// 幂等：存量库重启动不重复播种。
    func testSecondSeedInsertsNothing() throws {
        XCTAssertEqual(CategoryCatalog.seedBuiltIns(in: context), 9)
        try context.save()
        XCTAssertEqual(CategoryCatalog.seedBuiltIns(in: context), 0, "重复调用绝不重复插行")
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CSCore.Category>()), 9)
    }

    /// 只补缺、不改存量：用户改过名的栏目（含钉死三项）不被启动播种改回去。
    func testSeedDoesNotOverwriteExistingRows() throws {
        context.insert(Category(id: BuiltInCategory.dailyPatrol.rawValue, name: "巡检日常", sortOrder: 5))
        context.insert(Category(id: BuiltInCategory.hazard.rawValue, name: "隐患台账", sortOrder: 7))
        try context.save()

        XCTAssertEqual(CategoryCatalog.seedBuiltIns(in: context), 7, "只补缺的 7 个")
        try context.save()

        let daily = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CSCore.Category>(predicate: #Predicate { $0.id == "daily_patrol" })).first
        )
        XCTAssertEqual(daily.name, "巡检日常", "改名不被重置")
        XCTAssertEqual(daily.sortOrder, 5, "排序不被重置")
        let hazard = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CSCore.Category>(predicate: #Predicate { $0.id == "hazard" })).first
        )
        XCTAssertEqual(hazard.name, "隐患台账")
    }

    /// 删除守门：内置九栏一律不可删；自定义栏目可删。
    func testDeleteProtection() {
        for id in CategoryCatalog.builtInIds {
            XCTAssertFalse(CategoryCatalog.canDelete(id), "内置栏目 \(id) 不可删除")
        }
        XCTAssertTrue(CategoryCatalog.canDelete("jgj59_scaffolding"), "自定义/导入栏目可删")
        XCTAssertTrue(CategoryCatalog.canDelete("任意未知 id"), "未知 id 按自定义处理")
    }

    /// 改名守门：钉死三项（hazard / rectify_before / rectify_after）不可改名；
    /// 其余内置栏目与自定义栏目可改名。
    func testRenameProtection() {
        XCTAssertEqual(
            CategoryCatalog.pinnedSemanticIds,
            ["hazard", "rectify_before", "rectify_after"],
            "钉死三项与批次 B 隐患闭环的栏目 id 契约对齐"
        )
        for id in CategoryCatalog.pinnedSemanticIds {
            XCTAssertFalse(CategoryCatalog.canRename(id), "钉死栏目 \(id) 不可改名")
            XCTAssertFalse(CategoryCatalog.canDelete(id), "钉死栏目同时也不可删")
        }
        XCTAssertTrue(CategoryCatalog.canRename("daily_patrol"), "非钉死内置栏目可改名")
        XCTAssertTrue(CategoryCatalog.canRename("jgj59_safety_management"))
    }

    /// 内置九栏目 id 清单与 enum 契约一致（防 enum 改动悄悄扩缩名单）。
    func testBuiltInIdsMatchEnum() {
        XCTAssertEqual(
            CategoryCatalog.builtInIds,
            [
                "daily_patrol", "hazard", "rectify_before", "rectify_after",
                "pre_shift_briefing", "special_equipment", "edge_opening",
                "fire_hot_work", "civilized_construction",
            ]
        )
    }
}
