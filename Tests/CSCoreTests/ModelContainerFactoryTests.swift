import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class ModelContainerFactoryTests: XCTestCase {

    /// Schema 列表必须覆盖全部实体，不能漏。
    func testSchemaCoversAllSeventeenModels() {
        let names = Set(ModelContainerFactory.schemaModels.map { String(describing: $0) })
        XCTAssertEqual(names, [
            "Project", "Site", "Category", "Template", "WatermarkRule",
            "Capture", "Photo", "FileAsset", "Tag", "AuditLog", "UserProfile",
            "ChecklistItem",
            "Subcontractor", "SubcontractorOfficer", "Hazard",
            "MonthlyInspectionReport",
            "MajorHazardCriterion",
        ])
        XCTAssertEqual(ModelContainerFactory.schemaModels.count, 17, "实体数与 Schema 列表长度必须一致")
    }

    /// 容器能构造，且十二个实体都能在其中落库取回——验证 Schema 没有漏项。
    func testContainerCanPersistEveryEntity() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)

        let project = Project(name: "工地A")
        let site = Site(name: "1#楼", lat: 31.23, lng: 121.47, project: project)
        let category = CSCore.Category(id: "hazard", name: "隐患记录", sortOrder: 2)
        let template = Template(name: "隐患模板", category: category)
        let rule = WatermarkRule(fieldKey: "item", label: "检查项", source: .userInput, isRequired: true, sortOrder: 1)
        let capture = Capture(
            projectId: project.id, siteId: site.id, categoryId: category.id,
            itemName: "临边防护缺失", projectNameSnapshot: "工地A", siteNameSnapshot: "1#楼",
            lat: 31.23, lng: 121.47
        )
        let photo = Photo(role: .cover, originalPath: "original/a.enc", watermarkedPath: "watermarked/a.enc")
        let asset = FileAsset(kind: .original, relPath: "Photos/original/a.enc", byteSize: 1024)
        let tag = Tag(name: "临边防护")
        let log = AuditLog(action: .move, field: "projectId", fromValue: "p1", toValue: "p2")
        let profile = UserProfile(inspectorName: "张三")
        let checklistItem = ChecklistItem(
            name: "临边洞口防护", categoryId: BuiltInCategory.dailyPatrol.rawValue, isBuiltIn: true, sortOrder: 1
        )

        for model in [project] as [any PersistentModel] { context.insert(model) }
        context.insert(site); context.insert(category); context.insert(template)
        context.insert(rule); context.insert(capture); context.insert(photo)
        context.insert(asset); context.insert(tag); context.insert(log); context.insert(profile)
        context.insert(checklistItem)
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Project>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Site>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CSCore.Category>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Template>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WatermarkRule>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Photo>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FileAsset>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Tag>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AuditLog>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UserProfile>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChecklistItem>()), 1)
    }

    /// UserProfile 不得存工程名（架构已改为 Project/Site 实体）。
    func testUserProfileHasNoDenormalizedProjectName() throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let project = Project(name: "工地B")
        context.insert(project)

        let profile = UserProfile(inspectorName: "李四", defaultProjectId: project.id)
        context.insert(profile)
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<UserProfile>()).first)
        XCTAssertEqual(fetched.defaultProjectId, project.id, "默认工程以 ID 引用")
        XCTAssertEqual(fetched.inspectorName, "李四")

        // 改工程名后，配置里不该出现旧名字的副本
        project.name = "工地B-改名"
        try context.save()
        let refetched = try XCTUnwrap(try context.fetch(FetchDescriptor<UserProfile>()).first)
        XCTAssertEqual(refetched.defaultProjectId, project.id)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Project>()).first?.name, "工地B-改名")
    }
}
