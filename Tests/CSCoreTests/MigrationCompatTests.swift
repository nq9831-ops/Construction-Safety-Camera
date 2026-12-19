import XCTest
import SwiftData
@testable import CSCore

/// 「旧结构 → 新结构」迁移兼容测试。
///
/// 批次 A 给 `Capture`/`Project` 加字段、新增三个实体。SwiftData 轻量迁移的
/// 前提是**新增字段全部带默认值/可选**——这里用内存容器模拟存量库的实体形态
/// （旧调用点只填旧字段），验证：
/// 1. 新字段一律落到声明的默认值（存量数据语义不突变）；
/// 2. 存量关系（photos/tags/auditLogs 等）在新 Schema 下依旧完整；
/// 3. 「仅实拍」筛选对存量记录不回归（provenance 默认 .camera）。
@MainActor
final class MigrationCompatTests: XCTestCase {

    /// 全量 Schema（15 实体）内存容器，模拟升级后的库。
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
    }

    /// 旧版调用形态构造的 Capture（批次 A 之前的全部实参，新参数一律不传）。
    private func makeLegacyCapture() -> Capture {
        Capture(
            projectId: "p-1",
            siteId: "s-1",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "基坑支护变形观测",
            projectNameSnapshot: "旧工程",
            siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lat: 24.79, lng: 118.08,
            addressCache: "厦门市同安区",
            note: "正常",
            altitude: 32,
            heading: 137,
            weatherText: "晴 12°C",
            locationAccuracy: 5,
            mapTileData: nil,
            deletedAt: nil,
            isArchived: true
        )
    }

    /// 旧版调用形态构造的 Project（只有 id/name/createdAt）。
    private func makeLegacyProject() -> Project {
        Project(id: "p-1", name: "旧工程", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// 存量 Capture 升级后：新字段落默认值，旧字段原样保留。
    func testLegacyCaptureGetsNewFieldDefaults() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(makeLegacyCapture())
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(fetched.provenance, .camera, "存量记录必须判为相机实拍，否则「仅实拍」筛选把历史档案筛没了")
        XCTAssertEqual(fetched.provenanceRaw, CaptureProvenance.camera.rawValue)
        XCTAssertNil(fetched.subcontractorID, "存量记录没有隐患责任单位")
        XCTAssertNil(fetched.hazardBefore, "存量记录不挂隐患关系")
        XCTAssertNil(fetched.hazardAfter, "存量记录不挂隐患关系")
        // 旧字段不因迁移突变
        XCTAssertEqual(fetched.projectId, "p-1")
        XCTAssertEqual(fetched.itemName, "基坑支护变形观测")
        XCTAssertTrue(fetched.isArchived)
    }

    /// 存量 Project 升级后：配置字段全部落默认值，不替历史工程下判断。
    func testLegacyProjectGetsNewFieldDefaults() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(makeLegacyProject())
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Project>()).first)
        XCTAssertEqual(fetched.scale, .small, "存量工程档位=未设定，不给历史工程编造规模判断")
        XCTAssertNil(fetched.fullTitle)
        XCTAssertEqual(fetched.noticePrefix, "安字第", "编号前缀默认值驱动隐患编号形制")
        XCTAssertEqual(fetched.departmentName, "安质部")
        XCTAssertNil(fetched.parentCompanyTitle)
        XCTAssertEqual(fetched.name, "旧工程")
    }

    /// 存量数据（Capture+Photo+Tag+AuditLog+Category）在全量 Schema 下落库取回，
    /// 旧关系完整、新字段默认值齐备——模拟轻量迁移后的首轮读取。
    func testLegacyRecordRoundTripsWithIntactRelations() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let category = CSCore.Category(id: BuiltInCategory.hazard.rawValue, name: "隐患记录", sortOrder: 1)
        let capture = makeLegacyCapture()
        capture.categoryId = BuiltInCategory.hazard.rawValue
        let photo = Photo(role: .before, originalPath: "Photos/original/x.enc", watermarkedPath: "Photos/watermarked/x.enc")
        let tag = Tag(name: "临边防护")
        let log = AuditLog(action: .move, field: "projectId", fromValue: nil, toValue: "p-1")
        context.insert(category)
        context.insert(capture)
        context.insert(photo)
        context.insert(tag)
        context.insert(log)
        photo.capture = capture
        capture.tags = [tag]
        log.capture = capture
        try context.save()

        // 模拟「重启后重新读库」：新上下文取回。
        let reopened = ModelContext(container)
        let fetched = try XCTUnwrap(try reopened.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(fetched.photos.count, 1, "存量照片关系迁移后完整")
        XCTAssertEqual(fetched.photos.first?.role, .before)
        XCTAssertEqual(fetched.tags.map(\.name), ["临边防护"])
        XCTAssertEqual(fetched.auditLogs.count, 1)
        XCTAssertEqual(fetched.provenance, .camera)
        XCTAssertNil(fetched.subcontractorID)
    }

    /// 「仅实拍」筛选对存量数据不回归：按 provenanceRaw 过滤，存量全在相机侧。
    func testProvenanceFilterKeepsLegacyCaptures() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(makeLegacyCapture())
        let fresh = makeLegacyCapture()
        fresh.provenance = .lockscreen
        context.insert(fresh)
        try context.save()

        let cameraRaw = CaptureProvenance.camera.rawValue
        let descriptor = FetchDescriptor<Capture>(
            predicate: #Predicate { $0.provenanceRaw == cameraRaw }
        )
        let cameraOnly = try context.fetch(descriptor)
        XCTAssertEqual(cameraOnly.count, 1, "锁屏快拍不应混进「仅实拍」视图")
        XCTAssertEqual(cameraOnly.first?.itemName, "基坑支护变形观测")
    }
}
