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

    // MARK: 分包商 / 专职安全员 / 隐患（批次 A 实体）

    /// 在给定上下文里建分包商、专职安全员与隐患（含整改前后证据引用），
    /// 返回便于断言的关键 id。独立于 `seedRichData`：不影响既有用例的精确计数。
    @discardableResult
    private func seedSubcontractorAndHazard(in context: ModelContext) throws -> (
        subcontractorId: String, hazardId: String
    ) {
        let project = Project(id: "proj-sub-1", name: "厦沙高速", createdAt: Date(timeIntervalSince1970: 1_760_100_000))
        let onRecord = Subcontractor(
            id: "sub-1", name: "模板脚手架分包", managerName: "赵队长",
            phone: "13800000001", workerCount: 120,
            qualification: "模板脚手架专业承包不分等级",
            status: .onRecord, project: project
        )
        onRecord.createdAt = Date(timeIntervalSince1970: 1_760_100_100)
        let discharged = Subcontractor(
            id: "sub-2", name: "土方清退分包", workerCount: 30, status: .discharged
        )
        discharged.createdAt = Date(timeIntervalSince1970: 1_760_100_200)

        let certified = SubcontractorOfficer(
            id: "off-1", name: "张安全员", phone: "13900000001", isCertified: true
        )
        let uncertified = SubcontractorOfficer(id: "off-2", name: "李安全员", isCertified: false)
        let offDuty = SubcontractorOfficer(id: "off-3", name: "王安全员", phone: nil, isCertified: false)

        let before = Capture(
            id: "cap-before",
            projectId: "proj-sub-1",
            categoryId: BuiltInCategory.rectifyBefore.rawValue,
            itemName: "整改前现状",
            projectNameSnapshot: "厦沙高速",
            siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_100_300),
            lat: 24.79, lng: 118.08
        )
        let after = Capture(
            id: "cap-after",
            categoryId: BuiltInCategory.rectifyAfter.rawValue,
            itemName: "整改后复核",
            projectNameSnapshot: "厦沙高速",
            siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_100_400),
            lat: 24.79, lng: 118.08
        )

        let hazard = Hazard(
            id: "h-1",
            projectId: "proj-sub-1",
            number: "安字第 261219-01 号",
            content: "临边防护缺失",
            location: "2#楼东侧 12 层临边",
            rectificationAdvice: "补装定型化防护栏杆",
            deadline: Date(timeIntervalSince1970: 1_760_200_000),
            issuedBy: "王工",
            status: .open,
            noticeNumber: "安字第 261219-01 号",
            createdAt: Date(timeIntervalSince1970: 1_760_100_500)
        )
        hazard.majorMeasures = "卸载+加密监测"
        hazard.majorResponsibility = "模板脚手架分包（责任人：赵队长）"
        hazard.majorFunds = "安全文明施工费列支"
        hazard.majorPlanDeadline = Date(timeIntervalSince1970: 1_760_250_000)
        hazard.majorEmergencyPlan = "按应急预案 A-3 执行"
        hazard.subcontractor = onRecord

        let closedNoSub = Hazard(
            id: "h-2",
            number: "安字第 261218-02 号",
            content: "配电箱未上锁",
            status: .closed,
            createdAt: Date(timeIntervalSince1970: 1_760_100_600)
        )

        // 异构模型无法放进同一个数组字面量（SwiftData 泛型不协变），逐个插入。
        context.insert(project)
        context.insert(onRecord)
        context.insert(discharged)
        context.insert(certified)
        context.insert(uncertified)
        context.insert(offDuty)
        context.insert(before)
        context.insert(after)
        context.insert(hazard)
        context.insert(closedNoSub)
        certified.subcontractor = onRecord
        uncertified.subcontractor = onRecord
        offDuty.subcontractor = discharged
        hazard.beforeCaptures = [before]
        hazard.afterCaptures = [after]
        try context.save()
        return (subcontractorId: onRecord.id, hazardId: hazard.id)
    }

    /// 分包商/安全员/隐患全字段往返：导出 → 编码 → 解码 → 全新容器导入，数据与关系等价。
    func testSubcontractorAndHazardRoundTripIsEquivalent() throws {
        let contextA = ModelContext(containerA)
        try seedSubcontractorAndHazard(in: contextA)

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        XCTAssertEqual(payload.subcontractors?.count, 2)
        XCTAssertEqual(payload.subcontractorOfficers?.count, 3)
        XCTAssertEqual(payload.hazards?.count, 2)
        XCTAssertEqual(
            payload.recordCount,
            payload.projects.count + payload.subcontractors!.count
                + payload.subcontractorOfficers!.count + payload.captures.count + payload.hazards!.count,
            "recordCount 应计入三个新 section（1 工程 + 2 分包商 + 3 安全员 + 2 记录 + 2 隐患）"
        )

        let data = try payload.encoded()
        let decoded = try LibraryPayload.decode(from: data)

        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.conflictsKeptLocal, [])
        XCTAssertEqual(report.insertedCounts["Subcontractor"], 2)
        XCTAssertEqual(report.insertedCounts["SubcontractorOfficer"], 3)
        XCTAssertEqual(report.insertedCounts["Hazard"], 2)

        // 逐实体等价：重新导出 B 库，与 A 库快照字段级一致。
        let reExported = try LibrarySerializer.exportPayload(in: contextB)
        XCTAssertEqual(reExported.subcontractors, payload.subcontractors)
        XCTAssertEqual(reExported.subcontractorOfficers, payload.subcontractorOfficers)
        XCTAssertEqual(reExported.hazards, payload.hazards)

        // 关系重建：从 B 库对象图核对（不只是 DTO 相等）。
        let restoredSub = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == "sub-1" }
        )
        XCTAssertEqual(restoredSub.status, .onRecord)
        XCTAssertEqual(restoredSub.workerCount, 120)
        XCTAssertEqual(restoredSub.project?.id, "proj-sub-1", "分包商应挂回工程")
        XCTAssertEqual(restoredSub.createdAt, Date(timeIntervalSince1970: 1_760_100_100), "createdAt 应随快照恢复")
        XCTAssertEqual(
            restoredSub.officers.map(\.id).sorted(),
            ["off-1", "off-2"],
            "专职安全员应随分包商重建"
        )

        let restoredOfficer = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<SubcontractorOfficer>()).first { $0.id == "off-1" }
        )
        XCTAssertEqual(restoredOfficer.subcontractor?.id, "sub-1", "安全员的分包商反向引用应重建")

        let restoredHazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-1" }
        )
        XCTAssertEqual(restoredHazard.status, .open)
        XCTAssertEqual(restoredHazard.number, "安字第 261219-01 号")
        XCTAssertEqual(restoredHazard.deadline, Date(timeIntervalSince1970: 1_760_200_000))
        XCTAssertEqual(restoredHazard.subcontractor?.id, "sub-1", "受检单位应重建")
        XCTAssertTrue(restoredHazard.hasMajorFiveElements, "治理方案五要素应随快照恢复")
        XCTAssertEqual(restoredHazard.beforeCaptures.map(\.id), ["cap-before"])
        XCTAssertEqual(restoredHazard.afterCaptures.map(\.id), ["cap-after"])

        // 反向指针（Capture 侧的 hazardBefore/hazardAfter）应一并接上。
        let restoredBefore = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-before" }
        )
        XCTAssertEqual(restoredBefore.hazardBefore?.id, "h-1", "整改前照片的反向隐患指针应重建")
        let restoredAfter = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-after" }
        )
        XCTAssertEqual(restoredAfter.hazardAfter?.id, "h-1", "整改后照片的反向隐患指针应重建")

        // 清退状态与未指派隐患原样保留。
        let discharged = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == "sub-2" }
        )
        XCTAssertEqual(discharged.status, .discharged, "清退状态应随快照恢复")
        let closedNoSub = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-2" }
        )
        XCTAssertEqual(closedNoSub.status, .closed)
        XCTAssertNil(closedNoSub.subcontractor, "未指派分包商的隐患恢复后仍为 nil")
    }

    /// 同一快照（含三实体）导入两次：第二次全部跳过，不插重复记录。
    func testSubcontractorAndHazardSecondImportSkipsIdenticalRecords() throws {
        let contextA = ModelContext(containerA)
        try seedSubcontractorAndHazard(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)

        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        let secondReport = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        XCTAssertEqual(secondReport.totalInserted, 0, "第二次导入不应插入任何新记录")
        XCTAssertGreaterThanOrEqual(secondReport.skippedIdentical, 7, "三实体与证据记录应按 id 命中跳过")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Subcontractor>()), 2, "不产生重复分包商")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<SubcontractorOfficer>()), 3, "不产生重复安全员")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Hazard>()), 2, "不产生重复隐患")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Capture>()), 2)
    }

    /// 同 id 但内容不同 → 保留本机、如实报告冲突（分包商与隐患各一条）。
    func testSubcontractorAndHazardConflictsKeptLocal() throws {
        let contextA = ModelContext(containerA)
        try seedSubcontractorAndHazard(in: contextA)
        var payload = try LibrarySerializer.exportPayload(in: contextA)

        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        // 本机内容改掉（与快照分叉）。
        let localSub = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == "sub-1" }
        )
        localSub.workerCount = 150
        let localHazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-1" }
        )
        localHazard.content = "本机改过的隐患描述"
        try contextB.save()

        // 快照里的对应字段也改掉，制造「两边都改、内容不同」的冲突。
        payload.subcontractors![0].workerCount = 180
        payload.hazards![0].content = "备份里的隐患描述"
        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        XCTAssertEqual(
            report.conflictsKeptLocal,
            ["Subcontractor:sub-1", "Hazard:h-1"],
            "冲突必须如实报告"
        )
        XCTAssertEqual(localSub.workerCount, 150, "非破坏性：本机内容不得被覆盖")
        XCTAssertEqual(localHazard.content, "本机改过的隐患描述", "非破坏性：本机内容不得被覆盖")
    }

    /// 分包商删除后隐患指针置空的往返：A 机删除分包商（.nullify + 级联删安全员），
    /// 导出的快照里隐患的受检单位为空、安全员名录消失；B 机恢复后原样回放。
    func testSubcontractorDeletionRoundTripsAsNullifiedHazard() throws {
        let contextA = ModelContext(containerA)
        try seedSubcontractorAndHazard(in: contextA)

        // 删除在册分包商：隐患单据存活、指针自动置空；名下安全员级联删除。
        let sub = try XCTUnwrap(
            try contextA.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == "sub-1" }
        )
        contextA.delete(sub)
        try contextA.save()
        let survivingHazard = try XCTUnwrap(
            try contextA.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-1" }
        )
        XCTAssertNil(survivingHazard.subcontractor, "分包商删除后隐患指针应自动置空")
        XCTAssertFalse(survivingHazard.beforeCaptures.isEmpty, "证据照片不随分包商删除")

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        XCTAssertEqual(payload.subcontractors?.map(\.id), ["sub-2"], "被删分包商不应出现在快照里")
        XCTAssertEqual(payload.subcontractorOfficers?.map(\.id), ["off-3"], "名下安全员随级联消失")
        let hazardDTO = try XCTUnwrap(payload.hazards?.first { $0.id == "h-1" })
        XCTAssertNil(hazardDTO.subcontractorId, "置空后的指针在快照里就是缺省")

        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.insertedCounts["Hazard"], 2, "隐患单据必须活着恢复")

        let restoredHazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-1" }
        )
        XCTAssertNil(restoredHazard.subcontractor, "恢复端不得凭空挂回分包商")
        XCTAssertEqual(restoredHazard.beforeCaptures.map(\.id), ["cap-before"], "证据引用不受分包商删除影响")
    }

    /// 悬挂引用降级：隐患引用的记录/分包商不在快照里 → 跳过引用、单照插单据，不阻断恢复；
    /// 未知状态 raw 值按 §5.2 回落（隐患回 open、分包商回 on_record）。
    func testDanglingHazardReferencesDegradeGracefully() throws {
        let contextB = ModelContext(containerB)
        var payload = try LibrarySerializer.exportPayload(in: ModelContext(containerA))
        payload.hazards = [HazardDTO(
            id: "h-dangling",
            projectId: "proj-missing",
            number: "安字第 261219-99 号",
            subcontractorId: "sub-missing",
            content: "引用悬空的隐患",
            location: nil,
            rectificationAdvice: nil,
            deadline: nil,
            issuedBy: nil,
            statusRaw: "future_status",
            noticeNumber: nil,
            createdAt: Date(timeIntervalSince1970: 1_760_100_700),
            majorMeasures: nil,
            majorResponsibility: nil,
            majorFunds: nil,
            majorPlanDeadline: nil,
            majorEmergencyPlan: nil,
            beforeCaptureIds: ["cap-missing-1", "cap-missing-2"],
            afterCaptureIds: []
        )]
        payload.subcontractors = [SubcontractorDTO(
            id: "sub-dangling",
            name: "引用悬空的分包商",
            managerName: nil,
            phone: nil,
            workerCount: 0,
            qualification: nil,
            statusRaw: "future_state",
            createdAt: Date(timeIntervalSince1970: 1_760_100_800),
            projectId: "proj-missing"
        )]

        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.insertedCounts["Hazard"], 1, "悬挂引用不阻断隐患恢复")
        XCTAssertEqual(report.insertedCounts["Subcontractor"], 1)
        XCTAssertEqual(report.conflictsKeptLocal, [])

        let hazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-dangling" }
        )
        XCTAssertEqual(hazard.status, .open, "未知状态 raw 按表 §5.2 回落 open")
        XCTAssertNil(hazard.subcontractor, "分包商不在快照里 → 引用跳过")
        XCTAssertTrue(hazard.beforeCaptures.isEmpty, "引用的记录不在快照里 → 引用跳过")
        XCTAssertTrue(hazard.afterCaptures.isEmpty)
        XCTAssertEqual(hazard.projectId, "proj-missing", "projectId 是索引语义字符串，原样保留")

        let sub = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == "sub-dangling" }
        )
        XCTAssertEqual(sub.status, .onRecord, "未知状态 raw 按表 §5.2 回落 on_record")
        XCTAssertNil(sub.project, "工程不在快照里 → 引用跳过")
    }

    /// 旧版备份（无三个新 section 的键）照常恢复；恢复旧备份不得删掉/改写本机已有的新实体数据。
    func testLegacyPayloadWithoutNewSectionsStillRestores() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)
        let data = try payload.encoded()

        // 造「旧版备份」：去掉三个新键。
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "subcontractors"))
        XCTAssertNotNil(object.removeValue(forKey: "subcontractorOfficers"))
        XCTAssertNotNil(object.removeValue(forKey: "hazards"))
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let legacyPayload = try LibraryPayload.decode(from: legacyData)
        XCTAssertNil(legacyPayload.subcontractors, "旧备份解码后新 section 为 nil")
        XCTAssertNil(legacyPayload.subcontractorOfficers)
        XCTAssertNil(legacyPayload.hazards)

        // 「键缺失 = 显式 null」同义（规范 §3.3 全局约定 2）：显式 null 也照常解码。
        object["subcontractors"] = NSNull()
        object["subcontractorOfficers"] = NSNull()
        object["hazards"] = NSNull()
        let nullSectionsPayload = try LibraryPayload.decode(
            from: try JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(nullSectionsPayload.subcontractors)
        XCTAssertNil(nullSectionsPayload.subcontractorOfficers)
        XCTAssertNil(nullSectionsPayload.hazards)

        // 目标机先有新实体数据（新版 App 用过），再恢复旧备份：本机新实体数据必须原样保留。
        let contextB = ModelContext(containerB)
        try seedSubcontractorAndHazard(in: contextB)
        let report = try LibrarySerializer.importPayload(legacyPayload, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.conflictsKeptLocal, [])
        XCTAssertEqual(report.insertedCounts["Subcontractor"], nil, "旧备份没有新实体，不应插入")
        XCTAssertEqual(report.insertedCounts["Hazard"], nil)

        // 既有数据双向保留：旧备份的记录恢复进来，本机的新实体一条不少。
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Capture>()), 3, "cap-1 恢复 + 本机 2 条证据记录")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Subcontractor>()), 2, "非破坏性：本机分包商保留")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<SubcontractorOfficer>()), 3)
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Hazard>()), 2, "非破坏性：本机隐患保留")
    }


    // MARK: 批次 A 追加的 DTO 字段（provenance / subcontractorID / Project 配置）

    /// 工程配置字段与记录来源/责任单位全字段往返：导出 → 编码 → 解码 → 全新容器导入等价。
    func testProjectConfigAndCaptureProvenanceRoundTrip() throws {
        let contextA = ModelContext(containerA)
        let project = Project(
            id: "proj-cfg", name: "配置工程", createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            scale: .large,
            fullTitle: "中铁十二局集团厦沙高速项目部",
            noticePrefix: "厦沙安字第",
            departmentName: "安全质量部",
            parentCompanyTitle: "中铁十二局集团第一工程有限公司"
        )
        let capture = Capture(
            id: "cap-cfg", projectId: "proj-cfg",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "临边防护检查",
            projectNameSnapshot: "配置工程", siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_100),
            lat: 24.79, lng: 118.08,
            provenance: .lockscreen, subcontractorID: "sub-cfg"
        )
        let defaultCapture = Capture(
            id: "cap-default", projectId: "proj-cfg",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "默认来源记录",
            projectNameSnapshot: "配置工程", siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_200),
            lat: 24.79, lng: 118.08
        )
        contextA.insert(project)
        contextA.insert(capture)
        contextA.insert(defaultCapture)
        try contextA.save()

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        let projectDTO = try XCTUnwrap(payload.projects.first { $0.id == "proj-cfg" })
        XCTAssertEqual(projectDTO.scale, .large)
        XCTAssertEqual(projectDTO.fullTitle, "中铁十二局集团厦沙高速项目部")
        XCTAssertEqual(projectDTO.noticePrefix, "厦沙安字第")
        XCTAssertEqual(projectDTO.departmentName, "安全质量部")
        XCTAssertEqual(projectDTO.parentCompanyTitle, "中铁十二局集团第一工程有限公司")

        let captureDTO = try XCTUnwrap(payload.captures.first { $0.id == "cap-cfg" })
        XCTAssertEqual(captureDTO.provenance, .lockscreen)
        XCTAssertEqual(captureDTO.subcontractorID, "sub-cfg")
        let defaultDTO = try XCTUnwrap(payload.captures.first { $0.id == "cap-default" })
        XCTAssertEqual(defaultDTO.provenance, .camera)
        XCTAssertNil(defaultDTO.subcontractorID)

        // 线格式键名必须与模型实名一致（跨平台契约）。
        let data = try payload.encoded()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let projectJSON = try XCTUnwrap(
            (root["projects"] as? [[String: Any]])?.first { $0["id"] as? String == "proj-cfg" }
        )
        XCTAssertEqual(projectJSON["scale"] as? String, "large")
        XCTAssertEqual(projectJSON["fullTitle"] as? String, "中铁十二局集团厦沙高速项目部")
        XCTAssertEqual(projectJSON["noticePrefix"] as? String, "厦沙安字第")
        XCTAssertEqual(projectJSON["departmentName"] as? String, "安全质量部")
        XCTAssertEqual(projectJSON["parentCompanyTitle"] as? String, "中铁十二局集团第一工程有限公司")
        let captureJSON = try XCTUnwrap(
            (root["captures"] as? [[String: Any]])?.first { $0["id"] as? String == "cap-cfg" }
        )
        XCTAssertEqual(captureJSON["provenance"] as? String, "lockscreen")
        XCTAssertEqual(captureJSON["subcontractorID"] as? String, "sub-cfg")
        let defaultCaptureJSON = try XCTUnwrap(
            (root["captures"] as? [[String: Any]])?.first { $0["id"] as? String == "cap-default" }
        )
        XCTAssertEqual(defaultCaptureJSON["provenance"] as? String, "camera")
        XCTAssertNil(defaultCaptureJSON["subcontractorID"], "nil 可选字段省略键")

        let decoded = try LibraryPayload.decode(from: data)
        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.conflictsKeptLocal, [])

        let restoredProject = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Project>()).first { $0.id == "proj-cfg" }
        )
        XCTAssertEqual(restoredProject.scale, .large)
        XCTAssertEqual(restoredProject.fullTitle, "中铁十二局集团厦沙高速项目部")
        XCTAssertEqual(restoredProject.noticePrefix, "厦沙安字第")
        XCTAssertEqual(restoredProject.departmentName, "安全质量部")
        XCTAssertEqual(restoredProject.parentCompanyTitle, "中铁十二局集团第一工程有限公司")

        let restoredCapture = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-cfg" }
        )
        XCTAssertEqual(restoredCapture.provenance, .lockscreen)
        XCTAssertEqual(restoredCapture.provenanceRaw, "lockscreen")
        XCTAssertEqual(restoredCapture.subcontractorID, "sub-cfg")
        let restoredDefault = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-default" }
        )
        XCTAssertEqual(restoredDefault.provenance, .camera)
        XCTAssertNil(restoredDefault.subcontractorID)

        let reExported = try LibrarySerializer.exportPayload(in: contextB)
        XCTAssertEqual(reExported.projects, payload.projects)
        XCTAssertEqual(reExported.captures, payload.captures)
    }

    /// 旧备份缺新字段键（或显式 null）→ 解码为 nil；恢复按模型默认值补齐，不报错。
    func testLegacyPayloadWithoutNewDTOFieldsDecodesNilAndUsesDefaults() throws {
        let contextA = ModelContext(containerA)
        let project = Project(id: "proj-legacy", name: "旧工程", createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        let capture = Capture(
            id: "cap-legacy", projectId: "proj-legacy",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "旧记录",
            projectNameSnapshot: "旧工程", siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_100),
            lat: 24.79, lng: 118.08
        )
        contextA.insert(project)
        contextA.insert(capture)
        try contextA.save()

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try payload.encoded()) as? [String: Any]
        )
        let projectKeys = ["scale", "fullTitle", "noticePrefix", "departmentName", "parentCompanyTitle"]
        var projects = try XCTUnwrap(object["projects"] as? [[String: Any]])
        for index in projects.indices {
            for key in projectKeys { projects[index].removeValue(forKey: key) }
        }
        var captures = try XCTUnwrap(object["captures"] as? [[String: Any]])
        for index in captures.indices {
            captures[index].removeValue(forKey: "provenance")
            captures[index].removeValue(forKey: "subcontractorID")
        }
        object["projects"] = projects
        object["captures"] = captures

        let legacy = try LibraryPayload.decode(
            from: try JSONSerialization.data(withJSONObject: object)
        )
        let legacyProject = try XCTUnwrap(legacy.projects.first { $0.id == "proj-legacy" })
        XCTAssertNil(legacyProject.scale, "旧备份无键 → nil")
        XCTAssertNil(legacyProject.fullTitle)
        XCTAssertNil(legacyProject.noticePrefix)
        XCTAssertNil(legacyProject.departmentName)
        XCTAssertNil(legacyProject.parentCompanyTitle)
        let legacyCapture = try XCTUnwrap(legacy.captures.first { $0.id == "cap-legacy" })
        XCTAssertNil(legacyCapture.provenance, "旧备份无 provenance 键 → nil")
        XCTAssertNil(legacyCapture.subcontractorID)

        // 「键缺失 = 显式 null」同义（规范 §3.3 全局约定 2）：显式 null 解码结果一致。
        var nullObject = object
        var nullProjects = projects
        for index in nullProjects.indices {
            for key in projectKeys { nullProjects[index][key] = NSNull() }
        }
        var nullCaptures = captures
        for index in nullCaptures.indices {
            nullCaptures[index]["provenance"] = NSNull()
            nullCaptures[index]["subcontractorID"] = NSNull()
        }
        nullObject["projects"] = nullProjects
        nullObject["captures"] = nullCaptures
        let nullPayload = try LibraryPayload.decode(
            from: try JSONSerialization.data(withJSONObject: nullObject)
        )
        XCTAssertEqual(nullPayload.projects, legacy.projects)
        XCTAssertEqual(nullPayload.captures, legacy.captures)

        // 恢复旧备份：按模型默认值补齐。
        let contextB = ModelContext(containerB)
        let report = try LibrarySerializer.importPayload(legacy, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.conflictsKeptLocal, [])

        let restoredProject = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Project>()).first { $0.id == "proj-legacy" }
        )
        XCTAssertEqual(restoredProject.scale, .small)
        XCTAssertEqual(restoredProject.noticePrefix, "安字第")
        XCTAssertEqual(restoredProject.departmentName, "安质部")
        XCTAssertNil(restoredProject.fullTitle)
        XCTAssertNil(restoredProject.parentCompanyTitle)
        let restoredCapture = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-legacy" }
        )
        XCTAssertEqual(restoredCapture.provenance, .camera)
        XCTAssertNil(restoredCapture.subcontractorID)

        // 再次导出时新字段带上补齐后的默认值。
        let reExported = try LibrarySerializer.exportPayload(in: contextB)
        let exportedProject = try XCTUnwrap(reExported.projects.first { $0.id == "proj-legacy" })
        XCTAssertEqual(exportedProject.scale, .small)
        XCTAssertEqual(exportedProject.noticePrefix, "安字第")
        XCTAssertEqual(exportedProject.departmentName, "安质部")
        let exportedCapture = try XCTUnwrap(reExported.captures.first { $0.id == "cap-legacy" })
        XCTAssertEqual(exportedCapture.provenance, .camera)
        XCTAssertNil(exportedCapture.subcontractorID)
    }

    /// 旧备份缺新字段 + 本机已有默认值记录：按「缺键 = 默认值」归一化比对，不误报冲突。
    func testLegacyPayloadWithoutNewDTOFieldsSkipsIdenticalLocalDefaults() throws {
        let contextA = ModelContext(containerA)
        try seedRichData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try payload.encoded()) as? [String: Any]
        )
        var projects = try XCTUnwrap(object["projects"] as? [[String: Any]])
        for index in projects.indices {
            for key in ["scale", "fullTitle", "noticePrefix", "departmentName", "parentCompanyTitle"] {
                projects[index].removeValue(forKey: key)
            }
        }
        var captures = try XCTUnwrap(object["captures"] as? [[String: Any]])
        for index in captures.indices {
            captures[index].removeValue(forKey: "provenance")
            captures[index].removeValue(forKey: "subcontractorID")
        }
        object["projects"] = projects
        object["captures"] = captures
        let legacy = try LibraryPayload.decode(
            from: try JSONSerialization.data(withJSONObject: object)
        )

        let contextB = ModelContext(containerB)
        try seedRichData(in: contextB)
        let report = try LibrarySerializer.importPayload(legacy, into: contextB)
        try contextB.save()
        XCTAssertEqual(report.conflictsKeptLocal, [], "旧备份缺新字段不应把本机默认值误报成冲突")
        XCTAssertEqual(report.totalInserted, 0)
        XCTAssertGreaterThan(report.skippedIdentical, 0)
    }

    /// 新字段内容不一致 → 保留本机并如实报告冲突（工程与记录各一条）。
    func testNewFieldConflictsKeepLocal() throws {
        let contextA = ModelContext(containerA)
        let project = Project(id: "proj-1", name: "厦沙高速", createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        let capture = Capture(
            id: "cap-1", projectId: "proj-1",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "巡检",
            projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_100),
            lat: 24.79, lng: 118.08
        )
        contextA.insert(project)
        contextA.insert(capture)
        try contextA.save()

        var payload = try LibrarySerializer.exportPayload(in: contextA)
        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        let localProject = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Project>()).first { $0.id == "proj-1" }
        )
        localProject.scale = .large
        localProject.departmentName = "本机部门"
        let localCapture = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-1" }
        )
        localCapture.provenance = .imported
        localCapture.subcontractorID = "sub-local"
        try contextB.save()

        payload.projects[0].scale = .medium
        payload.projects[0].departmentName = "备份部门"
        payload.captures[0].provenance = .lockscreen
        payload.captures[0].subcontractorID = "sub-backup"
        let report = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()

        XCTAssertEqual(
            report.conflictsKeptLocal,
            ["Project:proj-1", "Capture:cap-1"],
            "新字段冲突必须如实报告"
        )
        XCTAssertEqual(localProject.scale, .large, "非破坏性：保留本机规模档位")
        XCTAssertEqual(localProject.departmentName, "本机部门", "非破坏性：保留本机部门名")
        XCTAssertEqual(localCapture.provenance, .imported, "非破坏性：保留本机来源")
        XCTAssertEqual(localCapture.subcontractorID, "sub-local", "非破坏性：保留本机责任单位")
    }

    /// 未知枚举 raw 值按规范 §5.2 回落（provenance → camera，scale → small），不让快照解码失败。
    func testUnknownProvenanceAndScaleRawFallBackToDefaults() throws {
        let contextA = ModelContext(containerA)
        let project = Project(id: "proj-1", name: "厦沙高速", createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        let capture = Capture(
            id: "cap-1", projectId: "proj-1",
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "巡检",
            projectNameSnapshot: "厦沙高速", siteNameSnapshot: "基坑东侧",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_100),
            lat: 24.79, lng: 118.08
        )
        contextA.insert(project)
        contextA.insert(capture)
        try contextA.save()

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try payload.encoded()) as? [String: Any]
        )
        var projects = try XCTUnwrap(object["projects"] as? [[String: Any]])
        projects[0]["scale"] = "future_scale"
        var captures = try XCTUnwrap(object["captures"] as? [[String: Any]])
        captures[0]["provenance"] = "future_source"
        object["projects"] = projects
        object["captures"] = captures

        let decoded = try LibraryPayload.decode(
            from: try JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(decoded.projects.first?.scale, .small)
        XCTAssertEqual(decoded.captures.first?.provenance, .camera)

        let contextB = ModelContext(containerB)
        _ = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()
        let restoredProject = try XCTUnwrap(try contextB.fetch(FetchDescriptor<Project>()).first)
        XCTAssertEqual(restoredProject.scale, .small)
        let restoredCapture = try XCTUnwrap(try contextB.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(restoredCapture.provenance, .camera)
    }
}
