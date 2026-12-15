import Foundation
import SwiftData

/// 一次巡检记录：一个检查事件，可包含多张照片（全景/特写/整改前后）。
///
/// 字段分两类，语义不可混用：
/// - `projectNameSnapshot` / `siteNameSnapshot`：拍摄瞬间的事实，已烧录进像素，**永不修改**
/// - `projectId` / `siteId`：当前归档归属，可随「移动照片」变化
@Model
public final class Capture {
    @Attribute(.unique) public var id: String

    /// 当前归档工程。为 nil 表示未归档。
    public var projectId: String?
    /// 当前归档地点。为 nil 表示未归档。
    public var siteId: String?
    /// 拍摄时选定的栏目。归类是拍摄动作的一部分。
    public var categoryId: String
    public var templateId: String?

    /// 检查项名称，来自用户拍前输入。
    public var itemName: String

    /// 拍摄时的工程名，烧录在水印像素里。归档移动不得改写此字段。
    public var projectNameSnapshot: String
    /// 拍摄时的地点名，烧录在水印像素里。归档移动不得改写此字段。
    public var siteNameSnapshot: String

    public var capturedAt: Date
    public var lat: Double
    public var lng: Double

    /// 逆地理编码或离线地名库得到的地址。可人工修正，故不入像素。
    public var addressCache: String?
    public var note: String?

    /// 进「最近删除」的时刻。`nil` 表示正常可见。
    ///
    /// 软删除而非直接物理删除：工地上误删一张取证照的代价很高（现场往往已经
    /// 回不去了），而图库形态的「最近删除」是用户已经习惯的兑错路径。
    /// 落盘文件在软删除阶段**一个也不动**，只有彻底删除（或超过保留期清理）才走
    /// `CaptureDeleter`。
    public var deletedAt: Date?

    /// 是否已归档进台账。
    ///
    /// `false` = **待归档**：现场先拍下来、回头再统一确认的那批。
    /// 默认 `true`——加这个字段时存量记录必须视为已归档，不能把历史数据变成待归档。
    public var isArchived: Bool = true

    @Relationship(deleteRule: .cascade, inverse: \Photo.capture)
    public var photos: [Photo] = []

    public var tags: [Tag] = []

    @Relationship(deleteRule: .cascade, inverse: \AuditLog.capture)
    public var auditLogs: [AuditLog] = []

    public init(
        id: String = UUID().uuidString,
        projectId: String? = nil,
        siteId: String? = nil,
        categoryId: String,
        templateId: String? = nil,
        itemName: String,
        projectNameSnapshot: String,
        siteNameSnapshot: String,
        capturedAt: Date = .now,
        lat: Double,
        lng: Double,
        addressCache: String? = nil,
        note: String? = nil,
        deletedAt: Date? = nil,
        isArchived: Bool = true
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
        self.deletedAt = deletedAt
        self.isArchived = isArchived
    }
}
