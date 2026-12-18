import Foundation

// MARK: - 库快照（library.enc 的明文结构）

/// 全部业务数据的可序列化快照：SwiftData 12 个实体 + 关系。
///
/// 设计要点：
/// - **关系一律用 id 表达**（`projectId` / `captureId` / `tagIds`…），不嵌套子结构——
///   恢复时按 id 逐个重建引用，多对多（标签）只落在 `CaptureDTO.tagIds` 一侧，
///   避免两处同时记录而互相矛盾。
/// - 所有 DTO 都是值类型且 `Equatable`：合并阶段用它和本机实体逐字段比对，
///   「同 id 且内容一致 → 跳过」「同 id 但内容不同 → 保留本机并如实报告」。
/// - 回收站状态（`deletedAt`）、待归档状态（`isArchived`）是普通字段原样进快照，
///   恢复后用户的回收站与待归档清单原样回来。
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
        checklistItems: [ChecklistItemDTO]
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
    }

    /// 快照里的记录总数（清单的 `recordCount` 与它同源）。
    public var recordCount: Int {
        projects.count + sites.count + categories.count + templates.count
            + watermarkRules.count + captures.count + photos.count + fileAssets.count
            + tags.count + auditLogs.count + (userProfile == nil ? 0 : 1) + checklistItems.count
    }

    // MARK: 编解码

    /// 编码为 library.enc 的明文字节（之后由编排器用主密钥加密落包）。
    /// 紧凑格式：这是纯二进制载荷，不需要人眼可读。
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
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

/// 工程。
public struct ProjectDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Date

    public init(id: String, name: String, createdAt: Date) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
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
        tagIds: [String]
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

    public init(
        id: String,
        name: String,
        categoryId: String,
        isBuiltIn: Bool,
        sortOrder: Int,
        createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.categoryId = categoryId
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
