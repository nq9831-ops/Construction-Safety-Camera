import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class ModelRelationTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(
            for: Project.self, Site.self, Category.self, Template.self, WatermarkRule.self,
            Capture.self, Photo.self, FileAsset.self, Tag.self, AuditLog.self,
            configurations: config
        )
    }

    /// 删除栏目应级联删模板，删模板应级联删字段规则，不留孤儿。
    func testDeletingCategoryCascadesThroughTemplatesAndRules() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let category = Category(id: BuiltInCategory.hazard.rawValue, name: "隐患记录", sortOrder: 2)
        let template = Template(id: "tpl_hazard", name: "隐患记录模板", category: category)
        let ruleTime = WatermarkRule(fieldKey: "time", label: "时间", source: .system, isRequired: true, sortOrder: 1)
        let ruleItem = WatermarkRule(fieldKey: "item", label: "检查项", source: .userInput, isRequired: true, sortOrder: 2)
        context.insert(category)
        context.insert(template)
        context.insert(ruleTime)
        context.insert(ruleItem)
        ruleTime.template = template
        ruleItem.template = template
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Template>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<WatermarkRule>()).count, 2)

        context.delete(category)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Template>()).count, 0, "模板应随栏目级联删除")
        XCTAssertEqual(try context.fetch(FetchDescriptor<WatermarkRule>()).count, 0, "字段规则应随模板级联删除")
    }

    /// 标签是多对多：一条可用于多个记录，一条记录可挂多个标签，双向可查。
    func testTagIsManyToManyAcrossCaptures() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let tagEdge = Tag(name: "临边防护")
        let tagZone = Tag(name: "2#楼东侧")
        let captureA = Capture(
            categoryId: BuiltInCategory.hazard.rawValue, itemName: "防护缺失",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼东侧", lat: 31.23, lng: 121.47
        )
        let captureB = Capture(
            categoryId: BuiltInCategory.hazard.rawValue, itemName: "防护松动",
            projectNameSnapshot: "工地A", siteNameSnapshot: "2#楼东侧", lat: 31.23, lng: 121.47
        )
        context.insert(tagEdge)
        context.insert(tagZone)
        context.insert(captureA)
        context.insert(captureB)

        captureA.tags = [tagEdge, tagZone]
        captureB.tags = [tagEdge]
        try context.save()

        let fetchedCaptures = try context.fetch(FetchDescriptor<Capture>())
        let fetchedTags = try context.fetch(FetchDescriptor<Tag>())

        let hazardA = try XCTUnwrap(fetchedCaptures.first { $0.itemName == "防护缺失" })
        XCTAssertEqual(Set(hazardA.tags.map(\.name)), ["临边防护", "2#楼东侧"], "一条记录应挂两个标签")

        let hazardB = try XCTUnwrap(fetchedCaptures.first { $0.itemName == "防护松动" })
        XCTAssertEqual(Set(hazardB.tags.map(\.name)), ["临边防护"], "另一条记录只挂一个标签")

        let tag = try XCTUnwrap(fetchedTags.first { $0.name == "临边防护" })
        XCTAssertEqual(tag.captures.count, 2, "同一标签应反向关联到两条记录")

        let zone = try XCTUnwrap(fetchedTags.first { $0.name == "2#楼东侧" })
        XCTAssertEqual(zone.captures.count, 1, "地点标签只关联一条记录")
    }

    /// 归档变更留痕：移动工程时能写下审计日志，且可反向从记录查到。
    func testAuditLogRecordsArchiveMove() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let capture = Capture(
            projectId: "project-a",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "日常巡查",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "1#楼",
            lat: 31.23, lng: 121.47
        )
        context.insert(capture)

        let log = AuditLog(action: .move, field: "projectId", fromValue: "project-a", toValue: "project-b")
        context.insert(log)
        log.capture = capture

        capture.projectId = "project-b"
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(fetched[0].projectId, "project-b")
        XCTAssertEqual(fetched[0].projectNameSnapshot, "工地A", "移动归档不得改写烧录快照")
        XCTAssertEqual(fetched[0].auditLogs.count, 1, "移动应留下一条审计日志")
        XCTAssertEqual(fetched[0].auditLogs[0].fromValue, "project-a")
        XCTAssertEqual(fetched[0].auditLogs[0].toValue, "project-b")
    }

    /// 一张照片应有原图/水印图/缩略图三个资产，删除照片时一并清理。
    func testPhotoOwnsThreeFileAssetsAndCascadesOnDelete() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let capture = Capture(
            categoryId: BuiltInCategory.dailyPatrol.rawValue, itemName: "巡查",
            projectNameSnapshot: "工地A", siteNameSnapshot: "1#楼", lat: 31.23, lng: 121.47
        )
        let photo = Photo(role: .cover, originalPath: "original/a.heic", watermarkedPath: "watermarked/a.jpg")
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        let assets = [
            FileAsset(kind: .original, relPath: "Photos/original/a.enc", byteSize: 3_000_000),
            FileAsset(kind: .watermarked, relPath: "Photos/watermarked/a.enc", byteSize: 1_500_000),
            FileAsset(kind: .thumb, relPath: "Caches/thumbs/a.enc", byteSize: 20_000),
        ]
        for asset in assets {
            context.insert(asset)
            asset.photo = photo
        }
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<FileAsset>()).count, 3)
        let fetchedPhoto = try XCTUnwrap(try context.fetch(FetchDescriptor<Photo>()).first)
        XCTAssertEqual(Set(fetchedPhoto.fileAssets.map(\.kind)), [.original, .watermarked, .thumb])

        context.delete(photo)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<FileAsset>()).count, 0, "文件资产应随照片级联删除")
    }
}
