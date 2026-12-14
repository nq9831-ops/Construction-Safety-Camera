import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class DataModelTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(
            for: Project.self, Site.self, Category.self, Capture.self, Photo.self,
            configurations: config
        )
    }

    /// 场景 B：一条隐患记录要能挂全景与特写两张，且角色可区分。
    func testCaptureHoldsMultiplePhotosWithDistinctRoles() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let capture = Capture(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地 A",
            siteNameSnapshot: "2#楼东侧",
            lat: 31.23, lng: 121.47
        )
        let cover = Photo(role: .cover, originalPath: "original/a.heic", watermarkedPath: "watermarked/a.jpg")
        let detail = Photo(role: .detail, originalPath: "original/b.heic", watermarkedPath: "watermarked/b.jpg")
        context.insert(capture)
        cover.capture = capture
        detail.capture = capture
        context.insert(cover)
        context.insert(detail)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(fetched.count, 1, "应只有一条巡检记录")
        XCTAssertEqual(fetched[0].photos.count, 2, "一条记录应挂两张照片")

        let roles = Set(fetched[0].photos.map(\.role))
        XCTAssertEqual(roles, [.cover, .detail], "两张照片的角色应可区分")
    }

    /// 删除工程应级联删除其下地点，避免留下孤儿点位。
    func testDeletingProjectCascadesToSites() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let project = Project(name: "工地 A")
        let siteA = Site(name: "1#楼", lat: 31.23, lng: 121.47, project: project)
        let siteB = Site(name: "2#楼", lat: 31.24, lng: 121.48, project: project)
        context.insert(project)
        context.insert(siteA)
        context.insert(siteB)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Site>()).count, 2)

        context.delete(project)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Site>()).count, 0, "地点应随工程级联删除")
    }

    /// 核心不变量：移动归档只改索引，不改写烧录进像素的快照字段。
    func testArchivingMoveDoesNotRewriteSnapshotFields() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let projectA = Project(name: "工地 A")
        let projectB = Project(name: "工地 B")
        context.insert(projectA)
        context.insert(projectB)

        let capture = Capture(
            projectId: projectA.id,
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "日常巡查",
            projectNameSnapshot: "工地 A",
            siteNameSnapshot: "2#楼东侧",
            lat: 31.23, lng: 121.47
        )
        context.insert(capture)
        try context.save()

        // 移动到工地 B
        capture.projectId = projectB.id
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(fetched[0].projectId, projectB.id, "归档归属应更新为工地 B")
        XCTAssertEqual(fetched[0].projectNameSnapshot, "工地 A", "快照字段必须保持拍摄时的事实")
    }
}
