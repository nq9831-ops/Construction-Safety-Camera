import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class ChecklistSeederTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
    }

    private func allItems(in context: ModelContext) throws -> [ChecklistItem] {
        try context.fetch(FetchDescriptor<ChecklistItem>())
    }

    /// 内置词条总数（与 BuiltInChecklist 内容一致），用于断言插入量。
    private var builtInTotal: Int {
        BuiltInChecklist.items.reduce(0) { $0 + $1.names.count }
    }

    /// 首次补种：全部词条入库，sortOrder 等于组内位置，categoryId 对齐九栏目。
    func testFirstSeedInsertsAllBuiltInItems() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let inserted = ChecklistSeeder.seed(in: context)
        try context.save()

        XCTAssertEqual(inserted, builtInTotal, "首次补种应插入全部内置词条")
        let items = try allItems(in: context)
        XCTAssertEqual(items.count, builtInTotal)
        XCTAssertTrue(items.allSatisfy(\.isBuiltIn))

        // 每组的 sortOrder 就是数组下标；categoryId 必须是九栏目之一。
        let categoryIds = Set(BuiltInCategory.allCases.map(\.rawValue))
        for group in BuiltInChecklist.items {
            let groupItems = items
                .filter { $0.categoryId == group.categoryId }
                .sorted { $0.sortOrder < $1.sortOrder }
            XCTAssertEqual(groupItems.map(\.name), group.names, "组内顺序应与词库定义一致")
        }
        XCTAssertTrue(items.allSatisfy { categoryIds.contains($0.categoryId) })
    }

    /// 幂等：重复补种（模拟每次启动）零插入，库不重复。
    func testRepeatedSeedDoesNotDuplicate() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let first = ChecklistSeeder.seed(in: context)
        try context.save()
        let second = ChecklistSeeder.seed(in: context)
        try context.save()
        let third = ChecklistSeeder.seed(in: context)
        try context.save()

        XCTAssertEqual(first, builtInTotal)
        XCTAssertEqual(second, 0, "第二次补种不应插入任何词条")
        XCTAssertEqual(third, 0, "第三次补种不应插入任何词条")
        XCTAssertEqual(try allItems(in: context).count, builtInTotal, "词条总数不得翻倍")
    }

    /// 去重键是「栏目 + 名称 + isBuiltIn」：用户自定义的同名词条不挡内置补种，
    /// 反之内置补种也不会顶掉自定义词条。
    func testCustomItemWithSameNameDoesNotBlockSeeding() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let categoryId = BuiltInCategory.dailyPatrol.rawValue

        context.insert(
            ChecklistItem(name: "临边洞口防护", categoryId: categoryId, isBuiltIn: false, sortOrder: 0)
        )
        try context.save()

        let inserted = ChecklistSeeder.seed(in: context)
        try context.save()

        XCTAssertEqual(inserted, builtInTotal, "同名自定义词条不应挡住内置词条补种")
        let duplicates = try allItems(in: context)
            .filter { $0.categoryId == categoryId && $0.name == "临边洞口防护" }
        XCTAssertEqual(duplicates.count, 2, "同名内置与自定义词条应共存")
        XCTAssertEqual(Set(duplicates.map(\.isBuiltIn)), [true, false])
    }

    /// 部分缺失时补种只补缺的那几条（模拟老用户升级：只差新版本新增的词条）。
    func testPartialSeedOnlyInsertsMissingItems() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        // 手动只种第一组的前两条
        let firstGroup = BuiltInChecklist.items[0]
        for (index, name) in firstGroup.names.prefix(2).enumerated() {
            context.insert(
                ChecklistItem(name: name, categoryId: firstGroup.categoryId, isBuiltIn: true, sortOrder: index)
            )
        }
        try context.save()

        let inserted = ChecklistSeeder.seed(in: context)
        try context.save()

        XCTAssertEqual(inserted, builtInTotal - 2, "只应补种缺失的词条")
        XCTAssertEqual(try allItems(in: context).count, builtInTotal)
    }
}
