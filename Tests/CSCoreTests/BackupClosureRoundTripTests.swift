import SwiftData
import XCTest
@testable import CSCore

/// 备份 / 恢复往返（关键路径自动化）：
/// 隐患闭环数据（分包商/安全员/整改前后证据/隐患单据/五要素）经 `LibrarySerializer`
/// 快照导出 → 编码 → 恢复合并后，记录数、关键字段、关系一致；
/// 再补一层加密包往返（主密钥加密载荷 + 密码封装主密钥 + 跨密钥重加密文件）。
@MainActor
final class BackupClosureRoundTripTests: XCTestCase {

    private var sourceContainer: ModelContainer!
    private var targetContainer: ModelContainer!
    private var temporaryDirectories: [URL] = []

    private let fixedCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 10) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = hour
        return fixedCalendar.date(from: components)!
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        sourceContainer = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        targetContainer = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
    }

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories = []
        sourceContainer = nil
        targetContainer = nil
        try super.tearDownWithError()
    }

    private func makeTemporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryDirectories.append(url)
        return url
    }

    // MARK: - 夹具：一条完整闭环的隐患数据

    @discardableResult
    private func seedClosureData(in context: ModelContext) throws -> (
        hazardId: String, beforeId: String, afterId: String, subcontractorId: String
    ) {
        let project = Project(
            id: "proj-closure-1",
            name: "厦沙高速",
            createdAt: date(2026, 12, 1),
            fullTitle: "厦沙高速A标段项目部",
            noticePrefix: "厦沙安字第"
        )
        let subcontractor = Subcontractor(
            id: "sub-closure-1",
            name: "××劳务分包有限公司",
            managerName: "赵队长",
            phone: "13800000001",
            workerCount: 120,
            qualification: "模板脚手架专业承包不分等级",
            status: .onRecord,
            project: project
        )
        subcontractor.createdAt = date(2026, 12, 2)
        let officer = SubcontractorOfficer(
            id: "off-closure-1",
            name: "张安全员",
            phone: "13900000001",
            isCertified: true
        )

        let before = Capture(
            id: "cap-closure-before",
            projectId: project.id,
            categoryId: BuiltInCategory.rectifyBefore.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: project.name,
            siteNameSnapshot: "2#楼",
            capturedAt: date(2026, 12, 19, hour: 9),
            lat: 24.79,
            lng: 118.08,
            note: "整改前现状",
            subcontractorID: subcontractor.id
        )
        let after = Capture(
            id: "cap-closure-after",
            projectId: project.id,
            categoryId: BuiltInCategory.rectifyAfter.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: project.name,
            siteNameSnapshot: "2#楼",
            capturedAt: date(2026, 12, 21, hour: 14),
            lat: 24.79,
            lng: 118.08,
            note: "整改后复核",
            subcontractorID: subcontractor.id
        )
        let photoBefore = Photo(
            id: "photo-closure-before",
            role: .cover,
            originalPath: "Photos/original/cap-closure-before.enc",
            watermarkedPath: "Photos/watermarked/cap-closure-before.enc",
            originalHash: String(repeating: "a", count: 64),
            thumbPath: "Caches/thumbs/photo-closure-before@512.jpg"
        )
        let photoAfter = Photo(
            id: "photo-closure-after",
            role: .cover,
            originalPath: "Photos/original/cap-closure-after.enc",
            watermarkedPath: "Photos/watermarked/cap-closure-after.enc",
            originalHash: String(repeating: "b", count: 64),
            thumbPath: "Caches/thumbs/photo-closure-after@512.jpg"
        )
        let assetBefore = FileAsset(
            id: "asset-closure-before",
            kind: .original,
            relPath: "Photos/original/cap-closure-before.enc",
            isEncrypted: true,
            byteSize: 2_048_000
        )
        let assetAfter = FileAsset(
            id: "asset-closure-after",
            kind: .watermarked,
            relPath: "Photos/watermarked/cap-closure-after.enc",
            isEncrypted: true,
            byteSize: 1_024_000
        )
        let thumbAsset = FileAsset(
            id: "asset-closure-thumb",
            kind: .thumb,
            relPath: "Caches/thumbs/photo-closure-before@512.jpg",
            isEncrypted: false,
            byteSize: 0
        )

        let hazard = Hazard(
            id: "h-closure-1",
            projectId: project.id,
            number: "厦沙安字第 261219-01 号",
            content: "临边防护栏杆缺失",
            location: "2#楼东侧 12 层临边",
            rectificationAdvice: "补齐定型化防护栏杆并挂警示牌",
            deadline: date(2026, 12, 21, hour: 23),
            issuedBy: "王工",
            status: .pendingReview,
            noticeNumber: "厦沙安字第 261219-01 号",
            createdAt: date(2026, 12, 19, hour: 10)
        )
        hazard.majorMeasures = "立即卸载并加密监测"
        hazard.majorResponsibility = "××劳务（责任人：赵队长）"
        hazard.majorFunds = "安全文明施工费列支 8 万元"
        hazard.majorPlanDeadline = date(2026, 12, 25)
        hazard.majorEmergencyPlan = "按深基坑应急预案 A-3 执行"
        hazard.rectificationReply = "已按通知单要求补齐定型化防护栏杆并挂设警示牌，申请复查。"
        hazard.replyItems = ["临边防护栏杆已补齐", "警示牌已挂设"]
        hazard.subcontractor = subcontractor

        context.insert(project)
        context.insert(subcontractor)
        context.insert(officer)
        context.insert(before)
        context.insert(after)
        context.insert(photoBefore)
        context.insert(photoAfter)
        context.insert(assetBefore)
        context.insert(assetAfter)
        context.insert(thumbAsset)
        context.insert(hazard)
        officer.subcontractor = subcontractor
        photoBefore.capture = before
        photoAfter.capture = after
        assetBefore.photo = photoBefore
        assetAfter.photo = photoAfter
        thumbAsset.photo = photoBefore
        hazard.beforeCaptures = [before]
        hazard.afterCaptures = [after]
        try context.save()

        return (hazard.id, before.id, after.id, subcontractor.id)
    }

    // MARK: - 全库快照往返

    /// 闭环数据导出 → 编码 → 全新容器导入：记录数、关键字段、关系全部一致，
    /// 重新导出与源快照字段级等价；二次导入全部跳过。
    func testClosureLibrarySnapshotRoundTrip() throws {
        let contextA = ModelContext(sourceContainer)
        let ids = try seedClosureData(in: contextA)

        let payload = try LibrarySerializer.exportPayload(in: contextA)
        XCTAssertEqual(payload.hazards?.count, 1)
        XCTAssertEqual(payload.subcontractors?.count, 1)
        XCTAssertEqual(payload.subcontractorOfficers?.count, 1)
        XCTAssertEqual(payload.captures.count, 2)
        XCTAssertEqual(payload.photos.count, 2)
        XCTAssertEqual(payload.fileAssets.count, 3)
        // recordCount 覆盖全部 section（含三个闭环相关实体）。
        XCTAssertEqual(
            payload.recordCount,
            payload.projects.count + payload.sites.count + payload.categories.count
                + payload.templates.count + payload.watermarkRules.count + payload.captures.count
                + payload.photos.count + payload.fileAssets.count + payload.tags.count
                + payload.auditLogs.count + (payload.userProfile == nil ? 0 : 1)
                + payload.checklistItems.count + (payload.subcontractors?.count ?? 0)
                + (payload.subcontractorOfficers?.count ?? 0) + (payload.hazards?.count ?? 0)
        )

        let encoded = try payload.encoded()
        let decoded = try LibraryPayload.decode(from: encoded)

        let contextB = ModelContext(targetContainer)
        let report = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()

        XCTAssertEqual(report.conflictsKeptLocal, [])
        XCTAssertEqual(report.insertedCounts["Project"], 1)
        XCTAssertEqual(report.insertedCounts["Subcontractor"], 1)
        XCTAssertEqual(report.insertedCounts["SubcontractorOfficer"], 1)
        XCTAssertEqual(report.insertedCounts["Capture"], 2)
        XCTAssertEqual(report.insertedCounts["Photo"], 2)
        XCTAssertEqual(report.insertedCounts["FileAsset"], 3)
        XCTAssertEqual(report.insertedCounts["Hazard"], 1)

        // 记录数核对（目标库实际行数）。
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Hazard>()), 1)
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Subcontractor>()), 1)
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<SubcontractorOfficer>()), 1)
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Capture>()), 2)

        // 关键字段核对：隐患单据。
        let restoredHazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == ids.hazardId }
        )
        XCTAssertEqual(restoredHazard.number, "厦沙安字第 261219-01 号")
        XCTAssertEqual(restoredHazard.noticeNumber, "厦沙安字第 261219-01 号")
        XCTAssertEqual(restoredHazard.projectId, "proj-closure-1")
        XCTAssertEqual(restoredHazard.content, "临边防护栏杆缺失")
        XCTAssertEqual(restoredHazard.location, "2#楼东侧 12 层临边")
        XCTAssertEqual(restoredHazard.rectificationAdvice, "补齐定型化防护栏杆并挂警示牌")
        XCTAssertEqual(restoredHazard.deadline, date(2026, 12, 21, hour: 23))
        XCTAssertEqual(restoredHazard.issuedBy, "王工")
        XCTAssertEqual(restoredHazard.status, .pendingReview, "非 open/closed 状态按 raw 原样恢复")
        XCTAssertEqual(restoredHazard.createdAt, date(2026, 12, 19, hour: 10))
        XCTAssertTrue(restoredHazard.hasMajorFiveElements, "五要素随快照恢复")
        XCTAssertEqual(restoredHazard.majorMeasures, "立即卸载并加密监测")
        XCTAssertEqual(restoredHazard.majorResponsibility, "××劳务（责任人：赵队长）")
        XCTAssertEqual(restoredHazard.majorFunds, "安全文明施工费列支 8 万元")
        XCTAssertEqual(restoredHazard.majorPlanDeadline, date(2026, 12, 25))
        XCTAssertEqual(restoredHazard.majorEmergencyPlan, "按深基坑应急预案 A-3 执行")
        // 整改回复与逐条完成情况随快照回来（旧包缺键时才是 nil / 空）。
        XCTAssertEqual(restoredHazard.rectificationReply, "已按通知单要求补齐定型化防护栏杆并挂设警示牌，申请复查。")
        XCTAssertEqual(restoredHazard.replyItems, ["临边防护栏杆已补齐", "警示牌已挂设"])

        // 关系核对：受检单位、证据前后、反向指针、分包商→安全员→工程。
        XCTAssertEqual(restoredHazard.subcontractor?.id, ids.subcontractorId)
        XCTAssertEqual(restoredHazard.beforeCaptures.map(\.id), [ids.beforeId])
        XCTAssertEqual(restoredHazard.afterCaptures.map(\.id), [ids.afterId])

        let restoredBefore = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == ids.beforeId }
        )
        XCTAssertEqual(restoredBefore.hazardBefore?.id, ids.hazardId)
        XCTAssertEqual(restoredBefore.photos.map(\.id), ["photo-closure-before"])
        XCTAssertEqual(restoredBefore.subcontractorID, ids.subcontractorId, "CaptureDTO.subcontractorID 随快照恢复")
        XCTAssertEqual(restoredBefore.provenance, .camera, "CaptureDTO.provenance 随快照恢复")
        let restoredAfter = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Capture>()).first { $0.id == ids.afterId }
        )
        XCTAssertEqual(restoredAfter.hazardAfter?.id, ids.hazardId)
        XCTAssertEqual(restoredAfter.photos.map(\.id), ["photo-closure-after"])

        let restoredSub = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Subcontractor>()).first { $0.id == ids.subcontractorId }
        )
        XCTAssertEqual(restoredSub.name, "××劳务分包有限公司")
        XCTAssertEqual(restoredSub.workerCount, 120)
        XCTAssertEqual(restoredSub.project?.id, "proj-closure-1")
        XCTAssertEqual(restoredSub.officers.map(\.id), ["off-closure-1"])
        XCTAssertEqual(restoredSub.hazards.map(\.id), [ids.hazardId], "分包商反向隐患关系应重建")
        let restoredOfficer = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<SubcontractorOfficer>()).first { $0.id == "off-closure-1" }
        )
        XCTAssertEqual(restoredOfficer.subcontractor?.id, ids.subcontractorId)
        XCTAssertTrue(restoredOfficer.isCertified)

        // 重新导出等价（逐 section）。
        let reExported = try LibrarySerializer.exportPayload(in: contextB)
        XCTAssertEqual(reExported.projects, payload.projects)
        XCTAssertEqual(reExported.captures, payload.captures)
        XCTAssertEqual(reExported.photos, payload.photos)
        XCTAssertEqual(reExported.fileAssets, payload.fileAssets)
        XCTAssertEqual(reExported.subcontractors, payload.subcontractors)
        XCTAssertEqual(reExported.subcontractorOfficers, payload.subcontractorOfficers)
        XCTAssertEqual(reExported.hazards, payload.hazards)

        // 二次导入幂等：不插重复记录。
        let second = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()
        XCTAssertEqual(second.totalInserted, 0, "第二次导入不应插入任何新记录")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Hazard>()), 1)
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Capture>()), 2)
    }

    /// 备份路径口径：闭环证据媒体（原图/水印图）进包，缩略图不进包；
    /// 引用路径集合包含缩略图（本机占用判定用）。
    func testClosureBackupPathsIncludeMediaExcludeThumbnails() throws {
        let context = ModelContext(sourceContainer)
        try seedClosureData(in: context)

        let backedUp = LibrarySerializer.backedUpRelPaths(in: context)
        XCTAssertEqual(
            backedUp,
            [
                "Photos/original/cap-closure-after.enc",
                "Photos/original/cap-closure-before.enc",
                "Photos/watermarked/cap-closure-after.enc",
                "Photos/watermarked/cap-closure-before.enc",
            ],
            "只备份加密媒体文件（资产行与照片路径取并集），缩略图不进包"
        )
        let referenced = LibrarySerializer.referencedRelPaths(in: context)
        XCTAssertTrue(referenced.isSuperset(of: backedUp))
        XCTAssertTrue(referenced.contains("Caches/thumbs/photo-closure-before@512.jpg"))
    }

    // MARK: - 加密包层往返

    /// 加密包层：源设备主密钥加密库快照 → 密码封装主密钥 → 新设备按密码解封、
    /// 解密、按 id 合并；跨密钥文件重加密落盘后本机密钥可解。密码错误在动数据前失败。
    func testEncryptedPackageRoundTripWithClosureData() throws {
        let contextA = ModelContext(sourceContainer)
        let ids = try seedClosureData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)
        let payloadData = try payload.encoded()

        let sourceKey = FileCrypto.generateKeyData()
        let targetKey = FileCrypto.generateKeyData()
        XCTAssertNotEqual(sourceKey, targetKey)
        let sourceCrypto = try FileCrypto(keyData: sourceKey)
        let targetCrypto = try FileCrypto(keyData: targetKey)

        let password = "闭环备份密码"
        let libraryCipher = try sourceCrypto.encrypt(payloadData)
        let envelope = try BackupKeyWrapper.wrap(masterKey: sourceKey, password: password)

        // 新设备：清单解码 + 密码解封（与恢复编排器同两步）。
        let encodedEnvelope = try envelope.encoded()
        let decodedEnvelope = try KeyWrapEnvelope.decode(from: encodedEnvelope)
        let unwrappedKey = try BackupKeyWrapper.unwrap(decodedEnvelope, password: password)
        XCTAssertEqual(unwrappedKey, sourceKey, "密码应解封出源设备主密钥")

        // 错误密码：解封失败，不触碰任何数据。
        XCTAssertThrowsError(try BackupKeyWrapper.unwrap(decodedEnvelope, password: "记错的密码")) { error in
            XCTAssertEqual(error as? BackupKeyError, .wrongPassword)
        }

        // 库快照密文被篡改：AES-GCM 解密失败，不产出半截数据。
        var tampered = libraryCipher
        tampered[tampered.count - 1] ^= 0x01
        XCTAssertThrowsError(try sourceCrypto.decrypt(tampered))

        // 正常解密 → 解码 → 合并到全新设备。
        let decryptedPayloadData = try sourceCrypto.decrypt(libraryCipher)
        XCTAssertEqual(decryptedPayloadData, payloadData, "解密后快照明文字节应一致")
        let decoded = try LibraryPayload.decode(from: decryptedPayloadData)
        let contextB = ModelContext(targetContainer)
        let report = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()

        XCTAssertEqual(report.conflictsKeptLocal, [])
        XCTAssertEqual(report.insertedCounts["Hazard"], 1)
        let restored = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == ids.hazardId }
        )
        XCTAssertEqual(restored.status, .pendingReview)
        XCTAssertEqual(restored.subcontractor?.id, ids.subcontractorId)
        XCTAssertEqual(restored.beforeCaptures.map(\.id), [ids.beforeId])
        XCTAssertEqual(restored.afterCaptures.map(\.id), [ids.afterId])
        XCTAssertTrue(restored.hasMajorFiveElements)

        // 媒体文件跨密钥重加密落盘：RestoreFileResolver 走 writeRestored。
        let sourceStore = FileStore(rootURL: try makeTemporaryDirectory("closure-source"))
        let targetStore = FileStore(rootURL: try makeTemporaryDirectory("closure-target"))
        let plain = Data("隐患整改前照片明文-2026".utf8)
        let sourceCipher = try sourceCrypto.encrypt(plain)
        let relPath = "Photos/original/cap-closure-before.enc"
        try sourceStore.write(sourceCipher, to: relPath)
        let entry = BackupFileEntry(
            path: relPath,
            byteCount: sourceCipher.count,
            sha256: BackupHashing.sha256Hex(of: sourceCipher)
        )
        XCTAssertNil(BackupVerifier.verify(sourceCipher, expected: entry), "清单哈希与密文一致")

        let decision = RestoreFileResolver.resolve(
            entry: entry,
            localData: nil,
            downloadedData: sourceCipher,
            localPathIsOwned: false,
            keysDiffer: true,
            sourceCrypto: try FileCrypto(keyData: unwrappedKey),
            targetCrypto: targetCrypto
        )
        guard case .writeRestored(let cipher) = decision else {
            return XCTFail("新设备应走 writeRestored，实际：\(decision)")
        }
        try targetStore.write(cipher, to: relPath)
        let restoredCipher = try targetStore.read(relPath: relPath)
        XCTAssertEqual(try targetCrypto.decrypt(restoredCipher), plain, "本机密钥必须能解开恢复后的文件")
        XCTAssertThrowsError(try sourceCrypto.decrypt(restoredCipher), "源密钥已解不开（整库只剩本机密钥）")
    }

    /// 复查结论/复查时间随快照往返：跨设备恢复后闭环记录不能丢。
    func testHazardReviewFieldsSurviveRoundTrip() throws {
        let contextA = ModelContext(sourceContainer)
        let ids = try seedClosureData(in: contextA)
        var payload = try LibrarySerializer.exportPayload(in: contextA)
        var hazards = payload.hazards ?? []
        let index = try XCTUnwrap(hazards.firstIndex { $0.id == ids.hazardId })
        hazards[index].statusRaw = HazardStatus.closed.rawValue
        hazards[index].reviewResult = "复查合格，销号"
        hazards[index].reviewedAt = date(2026, 12, 22, hour: 8)
        payload.hazards = hazards

        let decoded = try LibraryPayload.decode(from: try payload.encoded())
        let contextB = ModelContext(targetContainer)
        _ = try LibrarySerializer.importPayload(decoded, into: contextB)
        try contextB.save()

        let restored = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == ids.hazardId }
        )
        XCTAssertEqual(restored.status, .closed)
        XCTAssertEqual(restored.reviewResult, "复查合格，销号")
        XCTAssertEqual(restored.reviewedAt, date(2026, 12, 22, hour: 8))
    }

    /// 非破坏性合并：本机同 id 隐患已流转（closed），备份里是旧状态（pendingReview）→
    /// 保留本机并如实报告冲突；缺失的新隐患照常插入。
    func testImportKeepsLocalClosureProgressAndReportsConflict() throws {
        let contextA = ModelContext(sourceContainer)
        let ids = try seedClosureData(in: contextA)
        let payload = try LibrarySerializer.exportPayload(in: contextA)

        // 目标机先恢复，然后把隐患闭环推进到 closed（本机有更新的业务进展）。
        let contextB = ModelContext(targetContainer)
        _ = try LibrarySerializer.importPayload(payload, into: contextB)
        try contextB.save()
        let localHazard = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == ids.hazardId }
        )
        localHazard.status = .closed
        localHazard.reviewResult = "复查合格，销号"
        localHazard.reviewedAt = date(2026, 12, 22, hour: 8)
        try contextB.save()

        // 再导入旧备份（pendingReview）+ 一条新隐患。
        var incoming = payload
        incoming.hazards?.append(
            HazardDTO(
                id: "h-closure-2",
                projectId: "proj-closure-1",
                number: "厦沙安字第 261220-01 号",
                subcontractorId: ids.subcontractorId,
                content: "配电箱未上锁",
                location: nil,
                rectificationAdvice: nil,
                deadline: nil,
                issuedBy: "王工",
                statusRaw: HazardStatus.open.rawValue,
                noticeNumber: "厦沙安字第 261220-01 号",
                createdAt: date(2026, 12, 20),
                majorMeasures: nil,
                majorResponsibility: nil,
                majorFunds: nil,
                majorPlanDeadline: nil,
                majorEmergencyPlan: nil,
                beforeCaptureIds: [],
                afterCaptureIds: []
            )
        )
        let report = try LibrarySerializer.importPayload(incoming, into: contextB)
        try contextB.save()

        XCTAssertEqual(report.conflictsKeptLocal, ["Hazard:\(ids.hazardId)"], "冲突必须如实报告")
        XCTAssertEqual(report.insertedCounts["Hazard"], 1, "新隐患照常插入")
        XCTAssertEqual(localHazard.status, .closed, "非破坏性：本机已闭环状态不得被旧备份覆盖")
        XCTAssertEqual(localHazard.reviewResult, "复查合格，销号")
        let inserted = try XCTUnwrap(
            try contextB.fetch(FetchDescriptor<Hazard>()).first { $0.id == "h-closure-2" }
        )
        XCTAssertEqual(inserted.subcontractor?.id, ids.subcontractorId, "新隐患的受检单位应接上本机分包商")
        XCTAssertEqual(try contextB.fetchCount(FetchDescriptor<Hazard>()), 2)
    }
}
