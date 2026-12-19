import Foundation
import SwiftData

// MARK: - 合并报告

/// 库快照合并（按 id，非破坏性）的结果报告。
///
/// 合并规则（铁律：**绝不删除、绝不改写本机已有数据**）：
/// - 本机没有该 id → 插入备份里的记录；
/// - 本机有该 id 且逐字段一致 → 跳过（计数进 `skippedIdentical`）；
/// - 本机有该 id 但内容不同 → **保留本机**，并把冲突条目如实记进
///   `conflictsKeptLocal`，绝不静默吞掉。
public struct LibraryMergeReport: Equatable, Sendable {
    /// 各实体新增条数（键为实体名，如 "Capture"）。
    public var insertedCounts: [String: Int] = [:]
    /// 本机已有且内容一致、按规则跳过的条数。
    public var skippedIdentical: Int = 0
    /// 内容不一致而保留本机的条目（`"Capture:<id>"` 形态），如实向用户报告。
    public var conflictsKeptLocal: [String] = []

    public init() {}

    /// 新增记录总数。
    public var totalInserted: Int {
        insertedCounts.values.reduce(0, +)
    }

    mutating func recordInsert(entity: String) {
        insertedCounts[entity, default: 0] += 1
    }

    mutating func recordSkip() {
        skippedIdentical += 1
    }

    mutating func recordConflict(label: String) {
        conflictsKeptLocal.append(label)
    }
}

// MARK: - 序列化 / 反序列化

/// 全库快照的导出与按 id 合并导入。
///
/// 两个入口都要求调用方持有正确的上下文线程：SwiftData 的 `ModelContext`
/// 不是线程安全的，导出/导入必须在**创建该上下文的线程**上同步执行
/// （App 层在主上下文上调用，测试在内存库上下文上调用）。
///
/// 刻意不做 `context.save()`：写库时机归编排器（恢复是「文件先落地、库后合并」
/// 的多阶段流程，中途取消不应留下半截合并），调用方在合适的点自行保存。
public enum LibrarySerializer {

    // MARK: 导出

    /// 把上下文里的全部实体导出为快照（纯读取，不写库）。
    ///
    /// 各数组按 id 排序输出：SwiftData 的 fetch 顺序不保证稳定，
    /// 排序让两次导出（本机 ↔ 恢复后重新导出）逐字节可比，清单 diff 才有意义。
    public static func exportPayload(in context: ModelContext) throws -> LibraryPayload {
        func sortedById<T: PersistentModel>(_ models: [T], _ keyPath: KeyPath<T, String>) -> [T] {
            models.sorted { $0[keyPath: keyPath] < $1[keyPath: keyPath] }
        }
        let projects = sortedById(try context.fetch(FetchDescriptor<Project>()), \.id).map(snapshot(of:))
        let sites = sortedById(try context.fetch(FetchDescriptor<Site>()), \.id).map(snapshot(of:))
        let categories = sortedById(try context.fetch(FetchDescriptor<Category>()), \.id).map(snapshot(of:))
        let templates = sortedById(try context.fetch(FetchDescriptor<Template>()), \.id).map(snapshot(of:))
        let rules = sortedById(try context.fetch(FetchDescriptor<WatermarkRule>()), \.id).map(snapshot(of:))
        let captures = sortedById(try context.fetch(FetchDescriptor<Capture>()), \.id).map(snapshot(of:))
        let photos = sortedById(try context.fetch(FetchDescriptor<Photo>()), \.id).map(snapshot(of:))
        let assets = sortedById(try context.fetch(FetchDescriptor<FileAsset>()), \.id).map(snapshot(of:))
        let tags = sortedById(try context.fetch(FetchDescriptor<Tag>()), \.id).map(snapshot(of:))
        let logs = sortedById(try context.fetch(FetchDescriptor<AuditLog>()), \.id).map(snapshot(of:))
        let profile = try context.fetch(FetchDescriptor<UserProfile>()).first.map(snapshot(of:))
        let checklist = sortedById(try context.fetch(FetchDescriptor<ChecklistItem>()), \.id).map(snapshot(of:))
        let subcontractors = sortedById(try context.fetch(FetchDescriptor<Subcontractor>()), \.id).map(snapshot(of:))
        let officers = sortedById(try context.fetch(FetchDescriptor<SubcontractorOfficer>()), \.id).map(snapshot(of:))
        let hazards = sortedById(try context.fetch(FetchDescriptor<Hazard>()), \.id).map(snapshot(of:))
        let monthlyReports = sortedById(
            try context.fetch(FetchDescriptor<MonthlyInspectionReport>()), \.id
        ).map(snapshot(of:))
        let majorHazardCriteria = sortedById(
            try context.fetch(FetchDescriptor<MajorHazardCriterion>()), \.id
        ).map(snapshot(of:))

        return LibraryPayload(
            exportedAt: Date.now,
            projects: projects,
            sites: sites,
            categories: categories,
            templates: templates,
            watermarkRules: rules,
            captures: captures,
            photos: photos,
            fileAssets: assets,
            tags: tags,
            auditLogs: logs,
            userProfile: profile,
            checklistItems: checklist,
            subcontractors: subcontractors,
            subcontractorOfficers: officers,
            hazards: hazards,
            monthlyInspectionReports: monthlyReports,
            majorHazardCriteria: majorHazardCriteria
        )
    }

    // MARK: 文件路径集合

    /// 备份要打包的密文文件相对路径（去重、排序，保证清单确定性）。
    ///
    /// 来源是两处，取并集：`FileAsset(kind: original/watermarked)` 的 `relPath`，
    /// 以及 `Photo.originalPath` / `Photo.watermarkedPath`（防个别存量记录缺资产行）。
    /// 缩略图（`kind: .thumb`，明文在 Caches）**不进备份包**——恢复后可由原图重建。
    public static func backedUpRelPaths(in context: ModelContext) -> [String] {
        var paths = Set<String>()
        if let assets = try? context.fetch(FetchDescriptor<FileAsset>()) {
            for asset in assets where asset.isEncrypted {
                paths.insert(asset.relPath)
            }
        }
        if let photos = try? context.fetch(FetchDescriptor<Photo>()) {
            for photo in photos {
                if !photo.originalPath.isEmpty { paths.insert(photo.originalPath) }
                if !photo.watermarkedPath.isEmpty { paths.insert(photo.watermarkedPath) }
            }
        }
        return paths.sorted()
    }

    /// 本机库中已被记录占用的文件路径（恢复阶段的冲突判定依据）。
    ///
    /// 恢复某个文件时，若该路径已被本机既有记录占用且本机字节与备份不同，
    /// 就按非破坏性原则保留本机版本，把备份版本只校验不落地。
    public static func referencedRelPaths(in context: ModelContext) -> Set<String> {
        var paths = Set<String>()
        if let assets = try? context.fetch(FetchDescriptor<FileAsset>()) {
            for asset in assets {
                paths.insert(asset.relPath)
            }
        }
        if let photos = try? context.fetch(FetchDescriptor<Photo>()) {
            for photo in photos {
                if !photo.originalPath.isEmpty { paths.insert(photo.originalPath) }
                if !photo.watermarkedPath.isEmpty { paths.insert(photo.watermarkedPath) }
            }
        }
        return paths
    }

    // MARK: 导入（按 id 合并）

    /// 把快照合并进上下文。非破坏性：已存在的记录一律保留本机版本，
    /// 缺失的按 id 插入并重建关系。调用方在合适的时机 `context.save()`。
    public static func importPayload(
        _ payload: LibraryPayload,
        into context: ModelContext
    ) throws -> LibraryMergeReport {
        var report = LibraryMergeReport()

        // 已有实体一次性拉全，按 id 建索引；逐条查询在大库上是 O(n²)。
        var projectById = indexById(try context.fetch(FetchDescriptor<Project>()), \.id)
        var siteById = indexById(try context.fetch(FetchDescriptor<Site>()), \.id)
        var categoryById = indexById(try context.fetch(FetchDescriptor<Category>()), \.id)
        var templateById = indexById(try context.fetch(FetchDescriptor<Template>()), \.id)
        var ruleById = indexById(try context.fetch(FetchDescriptor<WatermarkRule>()), \.id)
        var captureById = indexById(try context.fetch(FetchDescriptor<Capture>()), \.id)
        var photoById = indexById(try context.fetch(FetchDescriptor<Photo>()), \.id)
        var assetById = indexById(try context.fetch(FetchDescriptor<FileAsset>()), \.id)
        var tagById = indexById(try context.fetch(FetchDescriptor<Tag>()), \.id)
        var logById = indexById(try context.fetch(FetchDescriptor<AuditLog>()), \.id)
        var profileById = indexById(try context.fetch(FetchDescriptor<UserProfile>()), \.id)
        var checklistByKey = checklistKeyIndex(try context.fetch(FetchDescriptor<ChecklistItem>()))
        var subcontractorById = indexById(try context.fetch(FetchDescriptor<Subcontractor>()), \.id)
        var officerById = indexById(try context.fetch(FetchDescriptor<SubcontractorOfficer>()), \.id)
        var hazardById = indexById(try context.fetch(FetchDescriptor<Hazard>()), \.id)
        var monthlyReportById = indexById(
            try context.fetch(FetchDescriptor<MonthlyInspectionReport>()), \.id
        )
        var majorHazardCriterionById = indexById(
            try context.fetch(FetchDescriptor<MajorHazardCriterion>()), \.id
        )

        // 工程与地点：父实体先落，子实体插入时就能接上引用。
        for dto in payload.projects {
            if let local = projectById[dto.id] {
                merge(
                    existing: snapshot(of: local), incoming: normalized(dto),
                    label: "Project:\(dto.id)", into: &report
                )
            } else {
                let model = Project(
                    id: dto.id, name: dto.name, createdAt: dto.createdAt,
                    scale: dto.scale ?? .small,
                    fullTitle: dto.fullTitle,
                    noticePrefix: dto.noticePrefix ?? "安字第",
                    departmentName: dto.departmentName ?? "安质部",
                    parentCompanyTitle: dto.parentCompanyTitle
                )
                context.insert(model)
                projectById[dto.id] = model
                report.recordInsert(entity: "Project")
            }
        }
        for dto in payload.sites {
            if let local = siteById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Site:\(dto.id)", into: &report)
            } else {
                let model = Site(
                    id: dto.id, name: dto.name, lat: dto.lat, lng: dto.lng,
                    project: dto.projectId.flatMap { projectById[$0] }
                )
                context.insert(model)
                siteById[dto.id] = model
                report.recordInsert(entity: "Site")
            }
        }
        for dto in payload.categories {
            if let local = categoryById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Category:\(dto.id)", into: &report)
            } else {
                let model = Category(id: dto.id, name: dto.name, sortOrder: dto.sortOrder)
                context.insert(model)
                categoryById[dto.id] = model
                report.recordInsert(entity: "Category")
            }
        }
        for dto in payload.templates {
            if let local = templateById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Template:\(dto.id)", into: &report)
            } else {
                let model = Template(
                    id: dto.id, name: dto.name, layoutJSON: dto.layoutJSON,
                    isBuiltIn: dto.isBuiltIn,
                    category: dto.categoryId.flatMap { categoryById[$0] }
                )
                context.insert(model)
                templateById[dto.id] = model
                report.recordInsert(entity: "Template")
            }
        }
        for dto in payload.watermarkRules {
            if let local = ruleById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "WatermarkRule:\(dto.id)", into: &report)
            } else {
                let model = WatermarkRule(
                    id: dto.id, fieldKey: dto.fieldKey, label: dto.label,
                    source: WatermarkFieldSource(rawValue: dto.sourceRaw) ?? .userInput,
                    isRequired: dto.isRequired, sortOrder: dto.sortOrder
                )
                context.insert(model)
                model.template = dto.templateId.flatMap { templateById[$0] }
                ruleById[dto.id] = model
                report.recordInsert(entity: "WatermarkRule")
            }
        }
        for dto in payload.tags {
            if let local = tagById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Tag:\(dto.id)", into: &report)
            } else {
                let model = Tag(id: dto.id, name: dto.name, colorHex: dto.colorHex)
                context.insert(model)
                tagById[dto.id] = model
                report.recordInsert(entity: "Tag")
            }
        }
        for dto in payload.captures {
            if let local = captureById[dto.id] {
                merge(
                    existing: snapshot(of: local), incoming: normalized(dto),
                    label: "Capture:\(dto.id)", into: &report
                )
            } else {
                let model = Capture(
                    id: dto.id,
                    projectId: dto.projectId,
                    siteId: dto.siteId,
                    categoryId: dto.categoryId,
                    templateId: dto.templateId,
                    itemName: dto.itemName,
                    projectNameSnapshot: dto.projectNameSnapshot,
                    siteNameSnapshot: dto.siteNameSnapshot,
                    capturedAt: dto.capturedAt,
                    lat: dto.lat,
                    lng: dto.lng,
                    addressCache: dto.addressCache,
                    note: dto.note,
                    altitude: dto.altitude,
                    heading: dto.heading,
                    weatherText: dto.weatherText,
                    locationAccuracy: dto.locationAccuracy,
                    mapTileData: dto.mapTileData,
                    deletedAt: dto.deletedAt,
                    isArchived: dto.isArchived,
                    provenance: dto.provenance ?? .camera,
                    subcontractorID: dto.subcontractorID
                )
                context.insert(model)
                // 多对多按 id 重建；引用的标签不在快照里（理论不该发生）就跳过，不阻断恢复。
                model.tags = dto.tagIds.compactMap { tagById[$0] }
                captureById[dto.id] = model
                report.recordInsert(entity: "Capture")
            }
        }
        for dto in payload.photos {
            if let local = photoById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Photo:\(dto.id)", into: &report)
            } else {
                let model = Photo(
                    id: dto.id,
                    role: PhotoRole(rawValue: dto.roleRaw) ?? .cover,
                    originalPath: dto.originalPath,
                    watermarkedPath: dto.watermarkedPath,
                    originalHash: dto.originalHash,
                    thumbPath: dto.thumbPath,
                    durationSeconds: dto.durationSeconds
                )
                context.insert(model)
                model.capture = dto.captureId.flatMap { captureById[$0] }
                photoById[dto.id] = model
                report.recordInsert(entity: "Photo")
            }
        }
        for dto in payload.fileAssets {
            if let local = assetById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "FileAsset:\(dto.id)", into: &report)
            } else {
                let model = FileAsset(
                    id: dto.id,
                    kind: FileAssetKind(rawValue: dto.kindRaw) ?? .watermarked,
                    relPath: dto.relPath,
                    isEncrypted: dto.isEncrypted,
                    byteSize: dto.byteSize
                )
                context.insert(model)
                model.photo = dto.photoId.flatMap { photoById[$0] }
                assetById[dto.id] = model
                report.recordInsert(entity: "FileAsset")
            }
        }
        for dto in payload.auditLogs {
            if let local = logById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "AuditLog:\(dto.id)", into: &report)
            } else {
                let model = AuditLog(
                    id: dto.id,
                    action: AuditAction(rawValue: dto.actionRaw) ?? .edit,
                    field: dto.field,
                    fromValue: dto.fromValue,
                    toValue: dto.toValue,
                    at: dto.at
                )
                context.insert(model)
                model.capture = dto.captureId.flatMap { captureById[$0] }
                logById[dto.id] = model
                report.recordInsert(entity: "AuditLog")
            }
        }
        // 分包商与专职安全员、隐患：父实体先落，子实体插入时就能接上引用。
        // 隐患必须排在 Capture/Photo 之后——整改前后证据引用记录 id，前面已建好索引。
        for dto in payload.subcontractors ?? [] {
            if let local = subcontractorById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "Subcontractor:\(dto.id)", into: &report)
            } else {
                let model = Subcontractor(
                    id: dto.id,
                    name: dto.name,
                    managerName: dto.managerName,
                    phone: dto.phone,
                    workerCount: dto.workerCount,
                    qualification: dto.qualification,
                    status: SubcontractorStatus(rawValue: dto.statusRaw) ?? .onRecord
                )
                model.createdAt = dto.createdAt
                context.insert(model)
                model.project = dto.projectId.flatMap { projectById[$0] }
                subcontractorById[dto.id] = model
                report.recordInsert(entity: "Subcontractor")
            }
        }
        for dto in payload.subcontractorOfficers ?? [] {
            if let local = officerById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "SubcontractorOfficer:\(dto.id)", into: &report)
            } else {
                let model = SubcontractorOfficer(
                    id: dto.id,
                    name: dto.name,
                    phone: dto.phone,
                    isCertified: dto.isCertified
                )
                context.insert(model)
                model.subcontractor = dto.subcontractorId.flatMap { subcontractorById[$0] }
                officerById[dto.id] = model
                report.recordInsert(entity: "SubcontractorOfficer")
            }
        }
        for dto in payload.hazards ?? [] {
            if let local = hazardById[dto.id] {
                merge(existing: snapshot(of: local), incoming: normalized(dto), label: "Hazard:\(dto.id)", into: &report)
            } else {
                let model = Hazard(
                    id: dto.id,
                    projectId: dto.projectId,
                    number: dto.number,
                    content: dto.content,
                    location: dto.location,
                    rectificationAdvice: dto.rectificationAdvice,
                    deadline: dto.deadline,
                    issuedBy: dto.issuedBy,
                    status: HazardStatus(rawValue: dto.statusRaw) ?? .open,
                    noticeNumber: dto.noticeNumber,
                    createdAt: dto.createdAt
                )
                context.insert(model)
                // 治理方案五要素不在构造器里，插入后补齐。
                model.majorMeasures = dto.majorMeasures
                model.majorResponsibility = dto.majorResponsibility
                model.majorFunds = dto.majorFunds
                model.majorPlanDeadline = dto.majorPlanDeadline
                model.majorEmergencyPlan = dto.majorEmergencyPlan
                // 整改回复与复查结论随快照回来，否则跨设备恢复会丢掉闭环记录。
                model.rectificationReply = dto.rectificationReply
                model.replyItemsRaw = dto.replyItemsRaw
                model.reviewResult = dto.reviewResult
                model.reviewedAt = dto.reviewedAt
                // 引用的分包商/记录不在快照里（分包商已清退、证据照片已删等）就跳过，
                // 不阻断恢复——隐患单据本身必须活着回来。
                model.subcontractor = dto.subcontractorId.flatMap { subcontractorById[$0] }
                model.beforeCaptures = dto.beforeCaptureIds.compactMap { captureById[$0] }
                model.afterCaptures = dto.afterCaptureIds.compactMap { captureById[$0] }
                // init 已按 statusRaw=="major" 自动置过一次；这里再按备份里的显式值兜底——
                // 覆盖「曾是重大、现已流转到待复查/已关闭」的历史记录（init 那一刻 status 不是
                // major，不会自动置位）。旧备份缺键时保留 init 已经推导出的值，不回退成 false。
                model.wasEverMajor = dto.wasEverMajor ?? model.wasEverMajor
                // 留痕字段，没有默认推导可言——旧备份缺键就保持 init 的空列表，不编造。
                model.majorCriteriaChecked = dto.majorCriteriaCheckedIds ?? model.majorCriteriaChecked
                model.isPlacardSupervised = dto.isPlacardSupervised ?? model.isPlacardSupervised
                model.majorReportedAt = dto.majorReportedAt
                hazardById[dto.id] = model
                report.recordInsert(entity: "Hazard")
            }
        }
        for dto in payload.monthlyInspectionReports ?? [] {
            if let local = monthlyReportById[dto.id] {
                merge(
                    existing: snapshot(of: local), incoming: dto,
                    label: "MonthlyInspectionReport:\(dto.id)", into: &report
                )
            } else {
                let model = MonthlyInspectionReport(
                    id: dto.id,
                    projectId: dto.projectId,
                    periodStart: dto.periodStart,
                    periodEnd: dto.periodEnd,
                    generatedAt: dto.generatedAt,
                    signerName: dto.signerName,
                    signedAt: dto.signedAt,
                    pdfRelPath: dto.pdfRelPath,
                    contentHash: dto.contentHash
                )
                context.insert(model)
                monthlyReportById[dto.id] = model
                report.recordInsert(entity: "MonthlyInspectionReport")
            }
        }
        for dto in payload.majorHazardCriteria ?? [] {
            if let local = majorHazardCriterionById[dto.id] {
                merge(
                    existing: snapshot(of: local), incoming: dto,
                    label: "MajorHazardCriterion:\(dto.id)", into: &report
                )
            } else {
                let model = MajorHazardCriterion(
                    id: dto.id, text: dto.text, sourceNote: dto.sourceNote,
                    sortOrder: dto.sortOrder, createdAt: dto.createdAt
                )
                context.insert(model)
                majorHazardCriterionById[dto.id] = model
                report.recordInsert(entity: "MajorHazardCriterion")
            }
        }
        // 用户配置单例：本机已有就保留本机（新手机上恢复后仍以本机当前设置为准），
        // 全新装机则把备份里的设置带过来。
        if let dto = payload.userProfile {
            if let local = profileById[dto.id] {
                merge(existing: snapshot(of: local), incoming: dto, label: "UserProfile:\(dto.id)", into: &report)
            } else {
                let model = UserProfile(
                    id: dto.id,
                    inspectorName: dto.inspectorName,
                    faceIdEnabled: dto.faceIdEnabled,
                    defaultProjectId: dto.defaultProjectId,
                    watermarkFieldKeys: dto.watermarkFieldKeys,
                    watermarkStyleJSON: dto.watermarkStyleJSON,
                    itemNameRequired: dto.itemNameRequired,
                    weatherEnabled: dto.weatherEnabled,
                    icloudSyncEnabled: dto.icloudSyncEnabled,
                    mapTileEnabled: dto.mapTileEnabled,
                    quickCaptureEnabled: dto.quickCaptureEnabled,
                    video4KEnabled: dto.video4KEnabled,
                    micMuted: dto.micMuted
                )
                context.insert(model)
                model.themeModeRaw = dto.themeModeRaw
                model.hasSeenOnboarding = dto.hasSeenOnboarding
                profileById[dto.id] = model
                report.recordInsert(entity: "UserProfile")
            }
        }
        // 检查项词条：内置词条每次启动按「栏目+名称」幂等补种，两台设备的 id 必然不同，
        // 按 id 合并会插出同名重复词条。所以词条的去重键是「栏目 + 名称 + 是否内置」：
        // 键相同即视为同一条（不比较 id 与时间戳，那两样在设备间天然不同），保留本机版本。
        for dto in payload.checklistItems {
            let key = checklistKey(of: dto)
            if checklistByKey[key] != nil {
                report.recordSkip()
            } else {
                let model = ChecklistItem(
                    id: dto.id,
                    name: dto.name,
                    categoryId: dto.categoryId,
                    isBuiltIn: dto.isBuiltIn,
                    sortOrder: dto.sortOrder,
                    createdAt: dto.createdAt,
                    scope: dto.scope,
                    content: dto.content,
                    method: dto.method,
                    frequency: dto.frequencyRaw.flatMap(InspectionFrequency.init(rawValue:))
                )
                context.insert(model)
                checklistByKey[key] = model
                report.recordInsert(entity: "ChecklistItem")
            }
        }

        return report
    }

    // MARK: 私有：比对与工具

    /// 已存在记录的合并判定：内容一致跳过，不一致保留本机并如实记录冲突。
    private static func merge<DTO: Equatable>(
        existing localDTO: DTO,
        incoming incomingDTO: DTO,
        label: String,
        into report: inout LibraryMergeReport
    ) {
        if localDTO == incomingDTO {
            report.recordSkip()
        } else {
            report.recordConflict(label: label)
        }
    }

    private static func indexById<T: PersistentModel>(_ models: [T], _ keyPath: KeyPath<T, String>)
        -> [String: T] {
        Dictionary(uniqueKeysWithValues: models.map { ($0[keyPath: keyPath], $0) })
    }

    /// 旧备份缺新字段（nil）时按模型默认值补齐后再与本机快照比对，
    /// 避免「本机是默认值、备份没带键」被误报成冲突（键缺失 = 模型默认值）。
    private static func normalized(_ dto: ProjectDTO) -> ProjectDTO {
        var dto = dto
        if dto.scale == nil { dto.scale = .small }
        if dto.noticePrefix == nil { dto.noticePrefix = "安字第" }
        if dto.departmentName == nil { dto.departmentName = "安质部" }
        return dto
    }

    /// 同上：旧备份缺 `provenance` 键等价于默认 `.camera`。
    private static func normalized(_ dto: CaptureDTO) -> CaptureDTO {
        var dto = dto
        if dto.provenance == nil { dto.provenance = .camera }
        return dto
    }

    /// 同上：旧备份缺 `wasEverMajor` 键时，按 `statusRaw == "major"` 回落——
    /// 与 `Hazard` 侧 init/setter 的自动推导逻辑保持一致，避免「本机已按同一推导补齐
    /// 该值、备份只是没带键」被误报成冲突。
    private static func normalized(_ dto: HazardDTO) -> HazardDTO {
        var dto = dto
        if dto.wasEverMajor == nil { dto.wasEverMajor = (dto.statusRaw == HazardStatus.major.rawValue) }
        if dto.majorCriteriaCheckedIds == nil { dto.majorCriteriaCheckedIds = [] }
        if dto.isPlacardSupervised == nil { dto.isPlacardSupervised = false }
        return dto
    }

    private static func checklistKey(of dto: ChecklistItemDTO) -> String {
        "\(dto.categoryId)|\(dto.name)|\(dto.isBuiltIn)"
    }

    private static func checklistKey(of model: ChecklistItem) -> String {
        "\(model.categoryId)|\(model.name)|\(model.isBuiltIn)"
    }

    /// 本机词条按去重键建索引（同键取第一条；正常情况下补种保证不会同键多条）。
    private static func checklistKeyIndex(_ models: [ChecklistItem]) -> [String: ChecklistItem] {
        var index: [String: ChecklistItem] = [:]
        for model in models {
            let key = checklistKey(of: model)
            if index[key] == nil { index[key] = model }
        }
        return index
    }

    // MARK: 实体 → DTO

    private static func snapshot(of model: Project) -> ProjectDTO {
        ProjectDTO(
            id: model.id, name: model.name, createdAt: model.createdAt,
            scale: model.scale, fullTitle: model.fullTitle,
            noticePrefix: model.noticePrefix, departmentName: model.departmentName,
            parentCompanyTitle: model.parentCompanyTitle
        )
    }

    private static func snapshot(of model: Site) -> SiteDTO {
        SiteDTO(id: model.id, name: model.name, lat: model.lat, lng: model.lng, projectId: model.project?.id)
    }

    private static func snapshot(of model: Category) -> CategoryDTO {
        CategoryDTO(id: model.id, name: model.name, sortOrder: model.sortOrder)
    }

    private static func snapshot(of model: Template) -> TemplateDTO {
        TemplateDTO(
            id: model.id, name: model.name, layoutJSON: model.layoutJSON,
            isBuiltIn: model.isBuiltIn, categoryId: model.category?.id
        )
    }

    private static func snapshot(of model: WatermarkRule) -> WatermarkRuleDTO {
        WatermarkRuleDTO(
            id: model.id, fieldKey: model.fieldKey, label: model.label,
            sourceRaw: model.sourceRaw, isRequired: model.isRequired,
            sortOrder: model.sortOrder, templateId: model.template?.id
        )
    }

    private static func snapshot(of model: Capture) -> CaptureDTO {
        CaptureDTO(
            id: model.id,
            projectId: model.projectId,
            siteId: model.siteId,
            categoryId: model.categoryId,
            templateId: model.templateId,
            itemName: model.itemName,
            projectNameSnapshot: model.projectNameSnapshot,
            siteNameSnapshot: model.siteNameSnapshot,
            capturedAt: model.capturedAt,
            lat: model.lat,
            lng: model.lng,
            addressCache: model.addressCache,
            note: model.note,
            altitude: model.altitude,
            heading: model.heading,
            locationAccuracy: model.locationAccuracy,
            weatherText: model.weatherText,
            mapTileData: model.mapTileData,
            deletedAt: model.deletedAt,
            isArchived: model.isArchived,
            // 多对多的集合语义与顺序无关：排序输出，导出才可复现。
            tagIds: model.tags.map(\.id).sorted(),
            provenance: model.provenance,
            subcontractorID: model.subcontractorID
        )
    }

    private static func snapshot(of model: Photo) -> PhotoDTO {
        PhotoDTO(
            id: model.id,
            roleRaw: model.roleRaw,
            originalPath: model.originalPath,
            watermarkedPath: model.watermarkedPath,
            originalHash: model.originalHash,
            thumbPath: model.thumbPath,
            durationSeconds: model.durationSeconds,
            captureId: model.capture?.id
        )
    }

    private static func snapshot(of model: FileAsset) -> FileAssetDTO {
        FileAssetDTO(
            id: model.id,
            kindRaw: model.kindRaw,
            relPath: model.relPath,
            isEncrypted: model.isEncrypted,
            byteSize: model.byteSize,
            photoId: model.photo?.id
        )
    }

    private static func snapshot(of model: Tag) -> TagDTO {
        TagDTO(id: model.id, name: model.name, colorHex: model.colorHex)
    }

    private static func snapshot(of model: AuditLog) -> AuditLogDTO {
        AuditLogDTO(
            id: model.id,
            actionRaw: model.actionRaw,
            field: model.field,
            fromValue: model.fromValue,
            toValue: model.toValue,
            at: model.at,
            captureId: model.capture?.id
        )
    }

    private static func snapshot(of model: Subcontractor) -> SubcontractorDTO {
        SubcontractorDTO(
            id: model.id,
            name: model.name,
            managerName: model.managerName,
            phone: model.phone,
            workerCount: model.workerCount,
            qualification: model.qualification,
            statusRaw: model.statusRaw,
            createdAt: model.createdAt,
            projectId: model.project?.id
        )
    }

    private static func snapshot(of model: SubcontractorOfficer) -> SubcontractorOfficerDTO {
        SubcontractorOfficerDTO(
            id: model.id,
            name: model.name,
            phone: model.phone,
            isCertified: model.isCertified,
            subcontractorId: model.subcontractor?.id
        )
    }

    private static func snapshot(of model: Hazard) -> HazardDTO {
        HazardDTO(
            id: model.id,
            projectId: model.projectId,
            number: model.number,
            subcontractorId: model.subcontractor?.id,
            content: model.content,
            location: model.location,
            rectificationAdvice: model.rectificationAdvice,
            deadline: model.deadline,
            issuedBy: model.issuedBy,
            statusRaw: model.statusRaw,
            noticeNumber: model.noticeNumber,
            createdAt: model.createdAt,
            majorMeasures: model.majorMeasures,
            majorResponsibility: model.majorResponsibility,
            majorFunds: model.majorFunds,
            majorPlanDeadline: model.majorPlanDeadline,
            majorEmergencyPlan: model.majorEmergencyPlan,
            // 证据引用与标签多对多同款：集合语义与顺序无关，排序输出保证导出可复现。
            beforeCaptureIds: model.beforeCaptures.map(\.id).sorted(),
            afterCaptureIds: model.afterCaptures.map(\.id).sorted(),
            rectificationReply: model.rectificationReply,
            replyItemsRaw: model.replyItemsRaw,
            reviewResult: model.reviewResult,
            reviewedAt: model.reviewedAt,
            wasEverMajor: model.wasEverMajor,
            majorCriteriaCheckedIds: model.majorCriteriaChecked,
            isPlacardSupervised: model.isPlacardSupervised,
            majorReportedAt: model.majorReportedAt
        )
    }

    private static func snapshot(of model: MonthlyInspectionReport) -> MonthlyInspectionReportDTO {
        MonthlyInspectionReportDTO(
            id: model.id,
            projectId: model.projectId,
            periodStart: model.periodStart,
            periodEnd: model.periodEnd,
            generatedAt: model.generatedAt,
            signerName: model.signerName,
            signedAt: model.signedAt,
            pdfRelPath: model.pdfRelPath,
            contentHash: model.contentHash
        )
    }

    private static func snapshot(of model: UserProfile) -> UserProfileDTO {
        UserProfileDTO(
            id: model.id,
            inspectorName: model.inspectorName,
            faceIdEnabled: model.faceIdEnabled,
            defaultProjectId: model.defaultProjectId,
            watermarkFieldKeys: model.watermarkFieldKeys,
            watermarkStyleJSON: model.watermarkStyleJSON,
            itemNameRequired: model.itemNameRequired,
            weatherEnabled: model.weatherEnabled,
            mapTileEnabled: model.mapTileEnabled,
            quickCaptureEnabled: model.quickCaptureEnabled,
            video4KEnabled: model.video4KEnabled,
            micMuted: model.micMuted,
            icloudSyncEnabled: model.icloudSyncEnabled,
            themeModeRaw: model.themeModeRaw,
            hasSeenOnboarding: model.hasSeenOnboarding
        )
    }

    private static func snapshot(of model: ChecklistItem) -> ChecklistItemDTO {
        ChecklistItemDTO(
            id: model.id,
            name: model.name,
            categoryId: model.categoryId,
            isBuiltIn: model.isBuiltIn,
            sortOrder: model.sortOrder,
            createdAt: model.createdAt,
            scope: model.scope,
            content: model.content,
            method: model.method,
            frequencyRaw: model.frequencyRaw
        )
    }

    private static func snapshot(of model: MajorHazardCriterion) -> MajorHazardCriterionDTO {
        MajorHazardCriterionDTO(
            id: model.id,
            text: model.text,
            sourceNote: model.sourceNote,
            sortOrder: model.sortOrder,
            createdAt: model.createdAt
        )
    }
}
