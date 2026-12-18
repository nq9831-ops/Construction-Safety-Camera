import SwiftData
import XCTest
@testable import CSCore

/// 全库快照导出 → 全新容器导入后的数据等价性，以及非破坏性合并规则。
///
/// 覆盖 12 个实体里的主要实体与关系：工程/地点、栏目/模板/规则、
/// 记录/照片/文件资产（含回收站状态）、标签多对多、审计留痕、用户配置、检查项词条。
@MainActor
final class BackupLibraryTests: XCTestCase {

    private var containerA: ModelContainer!
    private var containerB: ModelContainer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        containerA = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        containerB = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
    }

    override func tearDownWithError() throws {
        containerA = nil
        containerB = nil
        try super.tearDownWithError()
    }

    // MARK: 夹具：覆盖主要实体与关系的一套数据

    /// 在给定上下文里建一套有关系的业务数据，返回便于断言的关键 id。
    @discardableResult
    private func seedRichData(in context: ModelContext) throws -> (captureId: String, photoId: String) {
        let project = Project(id: "proj-1", name: "厦沙高速", createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        let site = Site(id: "site-1", name: "基坑东侧", lat: 24.79, lng: 118.08, project: project)
        let category = Category(id: BuiltInCategory.hazard.rawValue, name: "隐患记录", sortOrder: 2)
        let template = Template(id: "tpl-1", name: "隐患模板", layoutJSON: "{\"a\":1}", isBuiltIn: false, category: category)
        let rule = WatermarkRule(
            id: "rule-1", fieldKey: "time", label: "时间",
            source: .system, isRequired: true, sortOrder: 1
        )
        rule.template = template
        let tagEdge = Tag(id: "tag-1", name: "临边防护", colorHex: "#FF6B00")
        let tagZone = Tag(id: "tag-2", name: "2#楼东侧", colorHex: "#0A84FF")

        // 回收站里的记录：deletedAt 非空，验证回收站状态随快照走。
        let capture = Capture(
            id: "cap-1",
            projectId: "proj-1",
            siteId: "site-1",
            categoryId: BuiltInCategory.hazard.rawValue,
            templateId: "tpl-1",
            itemName: "临边防护缺失",
            projectNameSnapshot: "厦沙高速",
            siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_100),
            lat: 24.79,
            lng: 118.08,
            addressCache: "厦门市同安区",
            note: "已通知整改",
            altitude: 32,
            heading: 137,
            weatherText: "晴 29°C",
            locationAccuracy: 5,
            mapTileData: Data([0x89, 0x50, 0x4E, 0x47]),
            deletedAt: Date(timeIntervalSince1970: 1_760_010_000),
            isArchived: true
        )
        let photo = Photo(
            id: "photo-1",
            role: .cover,
            originalPath: "Photos/original/cap-1.enc",
            watermarkedPath: "Photos/watermarked/cap-1.enc",
            originalHash: String(repeating: "f", count: 64),
            thumbPath: "Caches/thumbs/photo-1@512.jpg",
            durationSeconds: nil
        )
        let assetOriginal = FileAsset(
            id: "asset-1", kind: .original, relPath: "Photos/original/cap-1.enc",
            isEncrypted: true, byteSize: 3_000_000
        )
        let assetWatermarked = FileAsset(
            id: "asset-2", kind: .watermarked, relPath: "Photos/watermarked/cap-1.enc",
            isEncrypted: true, byteSize: 1_500_000
        )
        let assetThumb = FileAsset(
            id: "asset-3", kind: .thumb, relPath: "Caches/thumbs/photo-1@512.jpg",
            isEncrypted: false, byteSize: 0
        )
        let log = AuditLog(
            id: "log-1", action: .move, field: "projectId",
            fromValue: nil, toValue: "proj-1", at: Date(timeIntervalSince1970: 1_760_000_200)
        )
        let customItem = ChecklistItem(
            id: "item-custom-1", name: "临时支护变形", categoryId: BuiltInCategory.hazard.rawValue,
            isBuiltIn: false, sortOrder: 0, createdAt: Date(timeIntervalSince1970: 1_760_000_300)
        )
        let profile = UserProfile(
            id: UserProfile.singletonId,
            inspectorName: "王工",
            faceIdEnabled: true,
            defaultProjectId: "proj-1",
            watermarkFieldKeys: ["time", "gps"],
            watermarkStyleJSON: "{\"fontScale\":1.2}",
            itemNameRequired: true,
            weatherEnabled: false,
            icloudSyncEnabled: false,
            mapTileEnabled: true,
            quickCaptureEnabled: false,
            video4KEnabled: false,
            micMuted: true
        )
        profile.themeModeRaw = ThemeMode.dark.rawValue

        // 异构模型无法放进同一个数组字面量（SwiftData 泛型不协变），逐个插入。
        context.insert(project)
        context.insert(site)
        context.insert(category)
        context.insert(template)
        context.insert(rule)
        context.insert(tagEdge)
        context.insert(tagZone)
        context.insert(capture)
        context.insert(photo)
        context.insert(assetOriginal)
        context.insert(assetWatermarked)
        context.insert(assetThumb)
        context.insert(log)
        context.insert(customItem)
        context.insert(profile)
        photo.capture = capture
        assetOriginal.photo = photo
        assetWatermarked.photo = photo
        assetThumb.photo = photo
        log.capture = capture
        capture.tags = [tagEdge, tagZone]
        try context.save()

        // 隐性关系断言：多对多与级联索引建立成功。
        XCTAssertEqual(capture.auditLogs.count, 1)
        return (captureId: capture.id, photoId: photo.id)
    }

    // MARK: 等价性

    /// 全实体导出 → 编码 → 解码 → 全新容器导入后，数据与关系等价、回收站状态保留。
    func testExportImportRoundTripIsEquivalent() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        let data = try payload.encoded()
        let decoded = try LibraryPayload.decode(from: data)

        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()

        // 导入报告：除内置补种外的全部实体一次性插入，无冲突。
        XCTAssertEqual(report.conflictsKeptLocal, [])
        XCTAssertGreaterThan(report.totalInserted, 0)

        // 逐实体比对：重新导出 B 库，与 A 库快照做字段级等价。
        let reExported = try LibrarySerializer.exportPayload(in: contextB)
        XCTAssertEqual(reExported.projects, payload.projects)
        XCTAssertEqual(reExported.sites, payload.sites)
        XCTAssertEqual(reExported.categories, payload.categories)
        XCTAssertEqual(reExported.templates, payload.templates)
        XCTAssertEqual(reExported.watermarkRules, payload.watermarkRules)
        XCTAssertEqual(reExported.captures, payload.captures)
        XCTAssertEqual(reExported.photos, payload.photos)
        XCTAssertEqual(reExported.fileAssets, payload.fileAssets)
        XCTAssertEqual(reExported.tags, payload.tags)
        XCTAssertEqual(reExported.auditLogs, payload.auditLogs)
        XCTAssertEqual(reExported.userProfile, payload.userProfile)
        XCTAssertEqual(reExported.checklistItems.filter { !$0.isBuiltIn }, payload.checklistItems.filter { !$0.isBuiltIn })

        // 关系重建：从 B 库对象图核对（不只是 DTO 相等）。
        let capture = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-1" }
        )
        XCTAssertEqual(capture.tags.map(\.id).sorted(), ["tag-1", "tag-2"], "多对多应重建")
        XCTAssertEqual(capture.auditLogs.count, 1, "审计留痕应挂回记录")
        XCTAssertEqual(capture.photos.count, 1, "照片应挂回记录")
        XCTAssertEqual(capture.deletedAt, payload.captures.first?.deletedAt, "回收站状态应保留")

        let photo = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Photo>()).first { $0.id == "photo-1" }
        )
        XCTAssertEqual(photo.fileAssets.map(\.id).sorted(), ["asset-1", "asset-2", "asset-3"])
        XCTAssertEqual(photo.capture?.id, "cap-1")

        let site = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Site>()).first { $0.id == "site-1" }
        )
        XCTAssertEqual(site.project?.id, "proj-1", "工程引用应重建")
    }

    /// 不认识的快照 schema 版本明确报错。
    func testPayloadRejectsUnknownSchemaVersion() throws {
        let payload = try LibrarySerializer.exportPayload(in: ModelContext(containerA))
        let data = try payload.encoded()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 999
        let futureData = try JSONSerialization.data(withJSONObject: object)

        XCTAssertThrowsError(try LibraryPayload.decode(from: futureData)) { error in
            XCTAssertEqual(error as? BackupFormatError, .unsupportedSchemaVersion(999))
        }
    }

    // MARK: 非破坏性合并

    /// 同一快照导入两次：第二次全部按「已存在且一致」跳过，不插重复记录。
    func testSecondImportSkipsIdenticalRecords() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)

        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        let secondReport = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        XCTAssertEqual(secondReport.totalInserted, 0, "第二次导入不应插入任何新记录")
        XCTAssertGreaterThan(secondReport.skippedIdentical, 0, "已有记录应按 id 命中并跳过")
        XCTAssertEqual(try contextB.fetch(FetchDescriptor<Capture>()).count, 1, "不产生重复记录")
    }

    /// 同 id 但内容不同 → 保留本机、如实报告冲突，不覆盖本机数据。
    func testImportKeepsLocalOnConflictAndReportsIt() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)
        var payload = try LibrarySerializer.exportPayload(in: contextA)

        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        // 本机把备注改掉（内容与快照分叉）。
        let localCapture = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-1" }
        )
        localCapture.note = "本机改过的备注"
        try contextB.save()

        // 快照里的备注也改掉，制造「两边都改、内容不同」的冲突。
        payload.captures[0].note = "备份里的备注"
        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        XCTAssertEqual(report.conflictsKeptLocal, ["Capture:cap-1"], "冲突必须如实报告")
        XCTAssertEqual(localCapture.note, "本机改过的备注", "非破坏性：本机内容不得被覆盖")
        XCTAssertEqual(try contextB.fetch(FetchDescriptor<Capture>()).count, 1)
    }

    /// 检查项词条按「栏目+名称+是否内置」去重：两台设备的内置词条 id 不同也不重复插入。
    func testChecklistItemsDeduplicateByContentKey() throws {
        let contextB = ModelContext(containerB)
        // 先补种内置词条（模拟新手机首启），拿到一个与快照不同 id 的同名词条。
        ChecklistSeeder.seed(in: contextB)
        try contextB.save()

        var payload = try LibrarySerializer.exportPayload(in: contextB)
        // 伪造「另一台设备」的快照：同名同栏目内置词条，但 id 不同、时间戳不同。
        let builtin = try XCTUnwrap(payload.checklistItems.first { $0.isBuiltIn })
        let foreignId = "foreign-\(builtin.id)"
        payload.checklistItems = [
            ChecklistItemDTO(
                id: foreignId, name: builtin.name, categoryId: builtin.categoryId,
                isBuiltIn: true, sortOrder: builtin.sortOrder,
                createdAt: builtin.createdAt.addingTimeInterval(3600)
            ),
        ]

        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        XCTAssertEqual(report.totalInserted, 0, "同内容词条不应重复插入")
        XCTAssertEqual(
            try contextB.fetch(FetchDescriptor<ChecklistItem>())
                .filter { $0.name == builtin.name && $0.categoryId == builtin.categoryId && $0.isBuiltIn }.count,
            1,
            "同名内置词条在库里只应有一条"
        )
    }

    /// 全新装机的空库导入带配置的快照：用户设置应随快照恢复。
    func testUserProfileRestoredOntoFreshDevice() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)
        XCTAssertNotNil(payload.userProfile)

        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.insertedCounts["UserProfile"], 1)

        let restored = try XCTUnwrap(try contextB.fetch(FetchDescriptor<UserProfile>()).first)
        XCTAssertEqual(restored.inspectorName, "王工")
        XCTAssertEqual(restored.themeMode, .dark)
        XCTAssertEqual(restored.defaultProjectId, "proj-1")
    }

    // MARK: 路径集合

    /// 备份路径 = 加密资产 ∪ 照片路径，不含缩略图（恢复后重建）。
    func testBackedUpRelPathsExcludeThumbnails() throws {
        let context = ModelContext(containerA)
        try seedRichData(in: context)

        let paths = LibrarySerializer.backedUpRelPaths(in: context)
        XCTAssertEqual(
            paths,
            ["Photos/original/cap-1.enc", "Photos/watermarked/cap-1.enc"],
            "只备份密文媒体文件"
        )

        // 引用集合是冲突判定依据：媒体路径全部在内，缩略图路径（本机记录占用）也在内，
        // 但它永远不会出现在备份清单里，所以不影响备份内容。
        let referenced = LibrarySerializer.referencedRelPaths(in: context)
        for path in paths {
            XCTAssertTrue(referenced.contains(path), "引用集合应包含媒体路径 \(path)")
        }
        XCTAssertTrue(referenced.contains("Caches/thumbs/photo-1@512.jpg"), "缩略图路径属于本机占用路径")
    }
}
