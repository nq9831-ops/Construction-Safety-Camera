import Foundation

// MARK: - 库快照（library.enc 的明文结构）

/// 全部业务数据的可序列化快照：SwiftData 15 个实体 + 关系。
///
/// 设计要点：
/// - **关系一律用 id 表达**（`projectId` / `captureId` / `tagIds`…），不嵌套子结构——
///   恢复时按 id 逐个重建引用，多对多（标签）只落在 `CaptureDTO.tagIds` 一侧，
///   避免两处同时记录而互相矛盾。
/// - 所有 DTO 都是值类型且 `Equatable`：合并阶段用它和本机实体逐字段比对，
///   「同 id 且内容一致 → 跳过」「同 id 但内容不同 → 保留本机并如实报告」。
/// - 回收站状态（`deletedAt`）、待归档状态（`isArchived`）是普通字段原样进快照，
///   恢复后用户的回收站与待归档清单原样回来。
/// - **批次 A 新增的三个 section（分包商/专职安全员/隐患）是可省略字段**：
///   Optional 属性走 JSONEncoder 的 encodeIfPresent / JSONDecoder 的 decodeIfPresent，
///   旧版备份没有这三个键照样解码恢复（解码后为 nil，合并阶段视同空数组）；
///   「键缺失」与「显式 null」同义（规范 §3.3 全局约定 2）。
public struct LibraryPayload: Codable, Equatable, Sendable {

    /// 当前快照 schema 版本。读取端只认这个版本，其余明确报错。
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// 快照导出时刻。
    public var exportedAt: Date

    public var projects: [ProjectDTO]
    public var sites: [SiteDTO]
    public var categories: [CategoryDTO]
    public var templates: [TemplateDTO]
    public var watermarkRules: [WatermarkRuleDTO]
    public var captures: [CaptureDTO]
    public var photos: [PhotoDTO]
    public var fileAssets: [FileAssetDTO]
    public var tags: [TagDTO]
    public var auditLogs: [AuditLogDTO]
    /// 单例配置。快照里至多一条。
    public var userProfile: UserProfileDTO?
    public var checklistItems: [ChecklistItemDTO]

    // MARK: 批次 A 实体（可省略 section：旧备份无这三个键照常恢复，解码后为 nil）

    /// 分包商名录。
    public var subcontractors: [SubcontractorDTO]?
    /// 分包商名下专职安全员。
    public var subcontractorOfficers: [SubcontractorOfficerDTO]?
    /// 隐患单据。
    public var hazards: [HazardDTO]?

    /// 月度检查报告记录（批次C余项，853号令第19条）。
    public var monthlyInspectionReports: [MonthlyInspectionReportDTO]?

    /// 重大事故隐患判定表条目（批次C余项，853号令第17条）。
    public var majorHazardCriteria: [MajorHazardCriterionDTO]?

    public init(
        exportedAt: Date,
        projects: [ProjectDTO],
        sites: [SiteDTO],
        categories: [CategoryDTO],
        templates: [TemplateDTO],
        watermarkRules: [WatermarkRuleDTO],
        captures: [CaptureDTO],
        photos: [PhotoDTO],
        fileAssets: [FileAssetDTO],
        tags: [TagDTO],
        auditLogs: [AuditLogDTO],
        userProfile: UserProfileDTO?,
        checklistItems: [ChecklistItemDTO],
        subcontractors: [SubcontractorDTO]? = nil,
        subcontractorOfficers: [SubcontractorOfficerDTO]? = nil,
        hazards: [HazardDTO]? = nil,
        monthlyInspectionReports: [MonthlyInspectionReportDTO]? = nil,
        majorHazardCriteria: [MajorHazardCriterionDTO]? = nil
    ) {
        self.schemaVersion = LibraryPayload.currentSchemaVersion
        self.exportedAt = exportedAt
        self.projects = projects
        self.sites = sites
        self.categories = categories
        self.templates = templates
        self.watermarkRules = watermarkRules
        self.captures = captures
        self.photos = photos
        self.fileAssets = fileAssets
        self.tags = tags
        self.auditLogs = auditLogs
        self.userProfile = userProfile
        self.checklistItems = checklistItems
        self.subcontractors = subcontractors
        self.subcontractorOfficers = subcontractorOfficers
        self.hazards = hazards
        self.monthlyInspectionReports = monthlyInspectionReports
        self.majorHazardCriteria = majorHazardCriteria
    }

    /// 快照里的记录总数（清单的 `recordCount` 与它同源）。
    public var recordCount: Int {
        projects.count + sites.count + categories.count + templates.count
            + watermarkRules.count + captures.count + photos.count + fileAssets.count
            + tags.count + auditLogs.count + (userProfile == nil ? 0 : 1) + checklistItems.count
            + (subcontractors?.count ?? 0) + (subcontractorOfficers?.count ?? 0)
            + (hazards?.count ?? 0) + (monthlyInspectionReports?.count ?? 0)
            + (majorHazardCriteria?.count ?? 0)
    }

    // MARK: 编解码

    /// 编码为 library.enc 的明文字节（之后由编排器用主密钥加密落包）。
    /// 紧凑格式：这是纯二进制载荷，不需要人眼可读。
    /// `sortedKeys` 只为让同一份快照两次导出逐字节可复现（测试向量重跑无 diff）；
    /// 规范仍不承诺键序，读端必须按 JSON 对象解析，不得按字节比对。
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// 从明文字节解码快照并校验 schema 版本。
    public static func decode(from data: Data) throws -> LibraryPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let payload = try decoder.decode(LibraryPayload.self, from: data)
            guard payload.schemaVersion == currentSchemaVersion else {
                throw BackupFormatError.unsupportedSchemaVersion(payload.schemaVersion)
            }
            return payload
        } catch let error as BackupFormatError {
            throw error
        } catch {
            throw BackupFormatError.malformed("库快照无法解析：\(error.localizedDescription)")
        }
    }
}

// MARK: - 各实体 DTO

// 枚举的线格式是 raw 字符串（§5.2）。解码遇到未知 raw 时如实回落到默认值
// （provenance → `.camera`，scale → `.small`），而不是让整份快照解码失败——
// 与导入阶段「未知枚举 raw 按表回落」的语义一致。
extension CaptureProvenance: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = CaptureProvenance(rawValue: raw) ?? .camera
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

extension ProjectScale: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ProjectScale(rawValue: raw) ?? .small
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// 工程。
///
/// 配置字段（规模档位/抬头/部门名/编号前缀）为批次 A 追加的**可选字段**：
/// 旧备份没有这些键时解码为 `nil`，恢复端按 `Project` 模型默认值补齐；
/// 追加字段不 bump `schemaVersion` / `formatVersion`（规范 §5「版本策略」）。
public struct ProjectDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Date
    /// 规模档位（§5.2 枚举 raw）。`nil` = 旧备份未带该键 → 恢复时按 `.small`。
    public var scale: ProjectScale?
    /// 项目部全称（文书抬头）。`nil` = 未填。
    public var fullTitle: String?
    /// 通知单编号前缀。`nil` = 旧备份未带该键 → 恢复时按 `"安字第"`。
    public var noticePrefix: String?
    /// 项目部安全管理部门名。`nil` = 旧备份未带该键 → 恢复时按 `"安质部"`。
    public var departmentName: String?
    /// 子公司抬头。`nil` = 未填。
    public var parentCompanyTitle: String?

    public init(
        id: String,
        name: String,
        createdAt: Date,
        scale: ProjectScale? = nil,
        fullTitle: String? = nil,
        noticePrefix: String? = nil,
        departmentName: String? = nil,
        parentCompanyTitle: String? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.scale = scale
        self.fullTitle = fullTitle
        self.noticePrefix = noticePrefix
        self.departmentName = departmentName
        self.parentCompanyTitle = parentCompanyTitle
    }
}

/// 施工地点。工程引用按 id。
public struct SiteDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var lat: Double
    public var lng: Double
    public var projectId: String?

    public init(id: String, name: String, lat: Double, lng: Double, projectId: String?) {
        self.id = id
        self.name = name
        self.lat = lat
        self.lng = lng
        self.projectId = projectId
    }
}

/// 九栏目。
public struct CategoryDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sortOrder: Int

    public init(id: String, name: String, sortOrder: Int) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }
}

/// 水印模板。栏目引用按 id。
public struct TemplateDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var layoutJSON: String?
    public var isBuiltIn: Bool
    public var categoryId: String?

    public init(id: String, name: String, layoutJSON: String?, isBuiltIn: Bool, categoryId: String?) {
        self.id = id
        self.name = name
        self.layoutJSON = layoutJSON
        self.isBuiltIn = isBuiltIn
        self.categoryId = categoryId
    }
}

/// 水印字段规则。模板引用按 id。
public struct WatermarkRuleDTO: Codable, Equatable, Sendable {
    public var id: String
    public var fieldKey: String
    public var label: String
    public var sourceRaw: String
    public var isRequired: Bool
    public var sortOrder: Int
    public var templateId: String?

    public init(
        id: String,
        fieldKey: String,
        label: String,
        sourceRaw: String,
        isRequired: Bool,
        sortOrder: Int,
        templateId: String?
    ) {
        self.id = id
        self.fieldKey = fieldKey
        self.label = label
        self.sourceRaw = sourceRaw
        self.isRequired = isRequired
        self.sortOrder = sortOrder
        self.templateId = templateId
    }
}

/// 巡检记录。含回收站状态（`deletedAt`）与归档状态，标签用 id 数组表达多对多。
public struct CaptureDTO: Codable, Equatable, Sendable {
    public var id: String
    public var projectId: String?
    public var siteId: String?
    public var categoryId: String
    public var templateId: String?
    public var itemName: String
    public var projectNameSnapshot: String
    public var siteNameSnapshot: String
    public var capturedAt: Date
    public var lat: Double
    public var lng: Double
    public var addressCache: String?
    public var note: String?
    public var altitude: Double?
    public var heading: Double?
    public var locationAccuracy: Double?
    public var weatherText: String?
    /// 定位小地图瓦片 PNG（拍摄时刻快照）。体积小（几十 KB 级），随快照走。
    public var mapTileData: Data?
    /// 回收站时刻。`nil` = 正常可见。
    public var deletedAt: Date?
    public var isArchived: Bool
    /// 多对多：本记录挂的标签 id。
    public var tagIds: [String]
    /// 影像来源（§5.2 枚举 raw）。`nil` = 旧备份未带该键 → 恢复时按 `.camera`。
    public var provenance: CaptureProvenance?
    /// 隐患责任单位（分包商）id。`nil` = 未指定。
    public var subcontractorID: String?

    public init(
        id: String,
        projectId: String?,
        siteId: String?,
        categoryId: String,
        templateId: String?,
        itemName: String,
        projectNameSnapshot: String,
        siteNameSnapshot: String,
        capturedAt: Date,
        lat: Double,
        lng: Double,
        addressCache: String?,
        note: String?,
        altitude: Double?,
        heading: Double?,
        locationAccuracy: Double?,
        weatherText: String?,
        mapTileData: Data?,
        deletedAt: Date?,
        isArchived: Bool,
        tagIds: [String],
        provenance: CaptureProvenance? = nil,
        subcontractorID: String? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.siteId = siteId
        self.categoryId = categoryId
        self.templateId = templateId
        self.itemName = itemName
        self.projectNameSnapshot = projectNameSnapshot
        self.siteNameSnapshot = siteNameSnapshot
        self.capturedAt = capturedAt
        self.lat = lat
        self.lng = lng
        self.addressCache = addressCache
        self.note = note
        self.altitude = altitude
        self.heading = heading
        self.locationAccuracy = locationAccuracy
        self.weatherText = weatherText
        self.mapTileData = mapTileData
        self.deletedAt = deletedAt
        self.isArchived = isArchived
        self.tagIds = tagIds
        self.provenance = provenance
        self.subcontractorID = subcontractorID
    }
}

/// 照片/视频。记录引用按 id。
public struct PhotoDTO: Codable, Equatable, Sendable {
    public var id: String
    public var roleRaw: String
    public var originalPath: String
    public var watermarkedPath: String
    public var originalHash: String?
    public var thumbPath: String?
    public var durationSeconds: Double?
    public var captureId: String?

    public init(
        id: String,
        roleRaw: String,
        originalPath: String,
        watermarkedPath: String,
        originalHash: String?,
        thumbPath: String?,
        durationSeconds: Double?,
        captureId: String?
    ) {
        self.id = id
        self.roleRaw = roleRaw
        self.originalPath = originalPath
        self.watermarkedPath = watermarkedPath
        self.originalHash = originalHash
        self.thumbPath = thumbPath
        self.durationSeconds = durationSeconds
        self.captureId = captureId
    }

    /// 是否视频（缩略图重建方式不同，App 层据此分流）。
    public var isVideo: Bool { roleRaw == PhotoRole.video.rawValue }
}

/// 落盘文件记录。照片引用按 id。
public struct FileAssetDTO: Codable, Equatable, Sendable {
    public var id: String
    public var kindRaw: String
    public var relPath: String
    public var isEncrypted: Bool
    public var byteSize: Int
    public var photoId: String?

    public init(
        id: String,
        kindRaw: String,
        relPath: String,
        isEncrypted: Bool,
        byteSize: Int,
        photoId: String?
    ) {
        self.id = id
        self.kindRaw = kindRaw
        self.relPath = relPath
        self.isEncrypted = isEncrypted
        self.byteSize = byteSize
        self.photoId = photoId
    }
}

/// 标签。与记录的多对多关系由 `CaptureDTO.tagIds` 单侧表达。
public struct TagDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var colorHex: String

    public init(id: String, name: String, colorHex: String) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}

/// 审计留痕。记录引用按 id。
public struct AuditLogDTO: Codable, Equatable, Sendable {
    public var id: String
    public var actionRaw: String
    public var field: String?
    public var fromValue: String?
    public var toValue: String?
    public var at: Date
    public var captureId: String?

    public init(
        id: String,
        actionRaw: String,
        field: String?,
        fromValue: String?,
        toValue: String?,
        at: Date,
        captureId: String?
    ) {
        self.id = id
        self.actionRaw = actionRaw
        self.field = field
        self.fromValue = fromValue
        self.toValue = toValue
        self.at = at
        self.captureId = captureId
    }
}

/// 用户配置单例（含拍摄人、水印偏好、开关等全部设置）。
public struct UserProfileDTO: Codable, Equatable, Sendable {
    public var id: String
    public var inspectorName: String
    public var faceIdEnabled: Bool
    public var defaultProjectId: String?
    public var watermarkFieldKeys: [String]?
    public var watermarkStyleJSON: String?
    public var itemNameRequired: Bool
    public var weatherEnabled: Bool
    public var mapTileEnabled: Bool
    public var quickCaptureEnabled: Bool
    public var video4KEnabled: Bool
    public var micMuted: Bool
    public var icloudSyncEnabled: Bool
    public var themeModeRaw: String
    public var hasSeenOnboarding: Bool

    public init(
        id: String,
        inspectorName: String,
        faceIdEnabled: Bool,
        defaultProjectId: String?,
        watermarkFieldKeys: [String]?,
        watermarkStyleJSON: String?,
        itemNameRequired: Bool,
        weatherEnabled: Bool,
        mapTileEnabled: Bool,
        quickCaptureEnabled: Bool,
        video4KEnabled: Bool,
        micMuted: Bool,
        icloudSyncEnabled: Bool,
        themeModeRaw: String,
        hasSeenOnboarding: Bool
    ) {
        self.id = id
        self.inspectorName = inspectorName
        self.faceIdEnabled = faceIdEnabled
        self.defaultProjectId = defaultProjectId
        self.watermarkFieldKeys = watermarkFieldKeys
        self.watermarkStyleJSON = watermarkStyleJSON
        self.itemNameRequired = itemNameRequired
        self.weatherEnabled = weatherEnabled
        self.mapTileEnabled = mapTileEnabled
        self.quickCaptureEnabled = quickCaptureEnabled
        self.video4KEnabled = video4KEnabled
        self.micMuted = micMuted
        self.icloudSyncEnabled = icloudSyncEnabled
        self.themeModeRaw = themeModeRaw
        self.hasSeenOnboarding = hasSeenOnboarding
    }
}

/// 检查项词条（内置 + 用户自定义）。
public struct ChecklistItemDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var categoryId: String
    public var isBuiltIn: Bool
    public var sortOrder: Int
    public var createdAt: Date

    /// 排查清单四要素（853号令第15条，批次C余项）：均为可选，旧备份无这些键时解码为 `nil`。
    public var scope: String?
    public var content: String?
    public var method: String?
    public var frequencyRaw: String?

    public init(
        id: String,
        name: String,
        categoryId: String,
        isBuiltIn: Bool,
        sortOrder: Int,
        createdAt: Date,
        scope: String? = nil,
        content: String? = nil,
        method: String? = nil,
        frequencyRaw: String? = nil
    ) {
        self.id = id
        self.name = name
        self.categoryId = categoryId
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.scope = scope
        self.content = content
        self.method = method
        self.frequencyRaw = frequencyRaw
    }
}

// MARK: - 批次 A 实体 DTO（分包商 / 专职安全员 / 隐患）

/// 分包商。工程引用按 id；名下安全员与隐患分别在各自 DTO 里反向引用。
public struct SubcontractorDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var managerName: String?
    public var phone: String?
    /// 施工人数。0 = 未知（不编造，合规检查按未知豁免）。
    public var workerCount: Int
    public var qualification: String?
    /// 状态枚举 raw（§5.2）：`on_record` / `discharged`。
    public var statusRaw: String
    public var createdAt: Date
    /// 所属工程。
    public var projectId: String?

    public init(
        id: String,
        name: String,
        managerName: String?,
        phone: String?,
        workerCount: Int,
        qualification: String?,
        statusRaw: String,
        createdAt: Date,
        projectId: String?
    ) {
        self.id = id
        self.name = name
        self.managerName = managerName
        self.phone = phone
        self.workerCount = workerCount
        self.qualification = qualification
        self.statusRaw = statusRaw
        self.createdAt = createdAt
        self.projectId = projectId
    }
}

/// 分包商名下的专职安全员。所属分包商引用按 id（悬挂引用恢复时置空，不阻断）。
public struct SubcontractorOfficerDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var phone: String?
    /// 是否持证（专职安全员证书）。
    public var isCertified: Bool
    /// 所属分包商。
    public var subcontractorId: String?

    public init(
        id: String,
        name: String,
        phone: String?,
        isCertified: Bool,
        subcontractorId: String?
    ) {
        self.id = id
        self.name = name
        self.phone = phone
        self.isCertified = isCertified
        self.subcontractorId = subcontractorId
    }
}

/// 隐患单据。分包商/工程引用按 id；整改前后证据按记录 id 数组单侧表达
/// （与 `CaptureDTO.tagIds` 同款：多对多/对多引用只落在隐患一侧，避免两处记录矛盾）。
public struct HazardDTO: Codable, Equatable, Sendable {
    public var id: String
    /// 所属工程（索引语义，与 `CaptureDTO.projectId` 同款，非关系强绑定）。
    public var projectId: String?
    /// 自动编号，如「安字第 261219-01 号」。
    public var number: String
    /// 受检单位（责任分包商）。`nil` = 未指派，或分包商已删除（.nullify 后导出为空）。
    public var subcontractorId: String?
    public var content: String
    public var location: String?
    public var rectificationAdvice: String?
    /// 整改时限（通知单口径）。`nil` = 未限定。
    public var deadline: Date?
    public var issuedBy: String?
    /// 状态枚举 raw（§5.2）：`open` / `pending_review` / `closed` / `overdue` / `major`。
    public var statusRaw: String
    /// 通知单号。与 `number` 可同值可不同（补录历史单据）。
    public var noticeNumber: String?
    public var createdAt: Date

    // MARK: 重大隐患治理方案五要素（853 号令 §17）

    public var majorMeasures: String?
    public var majorResponsibility: String?
    public var majorFunds: String?
    /// 治理方案时限（方案口径，与通知单口径的 `deadline` 分列）。
    public var majorPlanDeadline: Date?
    public var majorEmergencyPlan: String?

    // MARK: 整改前后证据（引用 Capture id，导出时升序）

    /// 整改前现状照片的记录 id。恢复时引用的记录不在快照里 → 跳过该引用，不阻断。
    public var beforeCaptureIds: [String]
    /// 整改后复核照片的记录 id。同上。
    public var afterCaptureIds: [String]

    // MARK: 整改回复与复查（批次 B 闭环记录；可省略字段：旧包缺键解码为 nil）

    /// 整改回复正文（回复单引用通知单编号 + 逐条完成情况 + 签字，代记口径）。
    public var rectificationReply: String?
    /// 逐条整改完成情况：模型落库是 JSON `[String]` 的 `Data`，DTO 原样镜像为
    /// base64 字符串，保证坏 JSON / 原始字节也能跨设备原样回来。
    public var replyItemsRaw: Data?
    /// 复查结论（如「复查合格，销号」/「复查不合格：…，退回整改」）。
    public var reviewResult: String?
    /// 复查时间。`nil` = 未复查。
    public var reviewedAt: Date?

    /// 曾判定为重大（持久标记，状态流转到待复查/已关闭后仍保留）。`nil` = 旧备份未带该键，
    /// 恢复时按 `statusRaw == "major"` 回落（与 `Hazard.wasEverMajor` 的默认推导一致）。
    public var wasEverMajor: Bool?

    /// 判定为重大隐患时勾中的判定表条目 id（`MajorHazardCriterion.id`）。`nil` = 旧备份未带该键，
    /// 留痕性质的字段，恢复时原样保留，不做回落推导。
    public var majorCriteriaCheckedIds: [String]?

    /// 挂牌督办标记（批次C余项，853号令第17条）。`nil` = 旧备份未带该键，按 false 回落
    /// （纯人工标记，没有默认推导逻辑，缺键等同未打过标）。
    public var isPlacardSupervised: Bool?
    /// 验收后报告监管部门的留痕时间（批次C余项，853号令第17/18条）。`nil` = 尚未报告。
    public var majorReportedAt: Date?

    public init(
        id: String,
        projectId: String?,
        number: String,
        subcontractorId: String?,
        content: String,
        location: String?,
        rectificationAdvice: String?,
        deadline: Date?,
        issuedBy: String?,
        statusRaw: String,
        noticeNumber: String?,
        createdAt: Date,
        majorMeasures: String?,
        majorResponsibility: String?,
        majorFunds: String?,
        majorPlanDeadline: Date?,
        majorEmergencyPlan: String?,
        beforeCaptureIds: [String],
        afterCaptureIds: [String],
        rectificationReply: String? = nil,
        replyItemsRaw: Data? = nil,
        reviewResult: String? = nil,
        reviewedAt: Date? = nil,
        wasEverMajor: Bool? = nil,
        majorCriteriaCheckedIds: [String]? = nil,
        isPlacardSupervised: Bool? = nil,
        majorReportedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.number = number
        self.subcontractorId = subcontractorId
        self.content = content
        self.location = location
        self.rectificationAdvice = rectificationAdvice
        self.deadline = deadline
        self.issuedBy = issuedBy
        self.statusRaw = statusRaw
        self.noticeNumber = noticeNumber
        self.createdAt = createdAt
        self.majorMeasures = majorMeasures
        self.majorResponsibility = majorResponsibility
        self.majorFunds = majorFunds
        self.majorPlanDeadline = majorPlanDeadline
        self.majorEmergencyPlan = majorEmergencyPlan
        self.beforeCaptureIds = beforeCaptureIds
        self.afterCaptureIds = afterCaptureIds
        self.rectificationReply = rectificationReply
        self.replyItemsRaw = replyItemsRaw
        self.reviewResult = reviewResult
        self.reviewedAt = reviewedAt
        self.wasEverMajor = wasEverMajor
        self.majorCriteriaCheckedIds = majorCriteriaCheckedIds
        self.isPlacardSupervised = isPlacardSupervised
        self.majorReportedAt = majorReportedAt
    }
}

/// 月度检查报告记录（批次C余项，853号令第19条）。PDF 本身走 `FileAsset`/`FileStore`
/// 老路径备份，这里只备份结构化元数据（周期、签字人、哈希）。
public struct MonthlyInspectionReportDTO: Codable, Equatable, Sendable {
    public var id: String
    public var projectId: String?
    public var periodStart: Date
    public var periodEnd: Date
    public var generatedAt: Date
    public var signerName: String?
    public var signedAt: Date?
    public var pdfRelPath: String
    public var contentHash: String?

    public init(
        id: String,
        projectId: String?,
        periodStart: Date,
        periodEnd: Date,
        generatedAt: Date,
        signerName: String?,
        signedAt: Date?,
        pdfRelPath: String,
        contentHash: String?
    ) {
        self.id = id
        self.projectId = projectId
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.generatedAt = generatedAt
        self.signerName = signerName
        self.signedAt = signedAt
        self.pdfRelPath = pdfRelPath
        self.contentHash = contentHash
    }
}

/// 重大事故隐患判定表条目（批次C余项，853号令第17条）。目录用户自行维护，详见模型文件头注释。
public struct MajorHazardCriterionDTO: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var sourceNote: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String,
        text: String,
        sourceNote: String,
        sortOrder: Int,
        createdAt: Date
    ) {
        self.id = id
        self.text = text
        self.sourceNote = sourceNote
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
