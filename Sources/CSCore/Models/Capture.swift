import Foundation
import SwiftData

/// 影像来源。台账的「仅实拍」筛选与受控导入（批次 G 交互）都从这里取值。
///
/// - `camera`：相机拍摄（照片与视频走同一条相机链路）。
/// - `lockscreen`：锁屏快拍扩展拍下、由主 App 收件入库。
/// - `imported`：受控导入（相册/文件）。导入链路 UI 在批次 G，字段先行落好。
public enum CaptureProvenance: String, CaseIterable, Sendable {
    case camera
    case lockscreen
    case imported
}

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

    /// 海拔（米）。`nil` = 当时没拿到定位。
    ///
    /// 存下来而不是每次重算：重烧水印要能还原初版像素，现场重算只会得到
    /// 另一个地点的海拔。
    public var altitude: Double?

    /// 拍摄时的方位角（度，0 = 正北）。`nil` = 罗盘不可用。
    public var heading: Double?

    /// 拍摄时的水平定位精度（米，CLLocation.horizontalAccuracy）。`nil` = 未记录。
    ///
    /// 烧进水印位置行的「±Xm」从这里来：重烧要能还原拍摄时刻的精度，
    /// 不能事后用当前定位算一个。可选字段，SwiftData 轻量迁移自动带过存量记录。
    public var locationAccuracy: Double?

    /// 拍摄时的天气文案（如「晴 12°C 东风 3 级」）。`nil` = 未开启或断网。
    ///
    /// 断网时**必须是 nil 而不是空串**：水印层对 nil 与空串都过滤，
    /// 但 nil 能让我们在「为什么没有这一行」上区分「没开」与「没网」。
    public var weatherText: String?

    /// 定位小地图瓦片的 PNG 字节（拍摄点 z=16 瓦片，OSM）。`nil` = 未开启或没拉到。
    ///
    /// 拍摄时落库、重烧时从这里还原——与 `locationAccuracy` 同一「拍摄时刻快照」语义，
    /// 不依赖重烧现场还有网。
    public var mapTileData: Data?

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

    /// 隐患责任单位（分包商）的 id。`nil` = 未指定。
    ///
    /// 与 `projectId`/`siteId` 同款「索引语义」：分包商清退/重建后按 id 挂接，
    /// 不用关系强绑定。隐患闭环（批次 B）从记录的责任单位聚合时以此为准。
    public var subcontractorID: String?

    /// 影像来源。落库存 raw，读出经 `provenance` 计算属性解包。
    ///
    /// 默认 `.camera`：存量记录全是相机拍的，轻量迁移必须把历史数据判为实拍，
    /// 不能让「仅实拍」筛选把老档案筛没了。
    public var provenanceRaw: String = CaptureProvenance.camera.rawValue

    /// 影像来源（经 `provenanceRaw` 解包；未知 raw 如实退 `.camera`）。
    public var provenance: CaptureProvenance {
        get { CaptureProvenance(rawValue: provenanceRaw) ?? .camera }
        set { provenanceRaw = newValue.rawValue }
    }

    /// 整改前现状照片（反向关系，隐患闭环在批次 B 接管）。
    @Relationship(deleteRule: .nullify, inverse: \Hazard.beforeCaptures)
    public var hazardBefore: Hazard?

    /// 整改后复核照片（反向关系，隐患闭环在批次 B 接管）。
    @Relationship(deleteRule: .nullify, inverse: \Hazard.afterCaptures)
    public var hazardAfter: Hazard?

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
        altitude: Double? = nil,
        heading: Double? = nil,
        weatherText: String? = nil,
        locationAccuracy: Double? = nil,
        mapTileData: Data? = nil,
        deletedAt: Date? = nil,
        isArchived: Bool = true,
        provenance: CaptureProvenance = .camera,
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
        self.weatherText = weatherText
        self.locationAccuracy = locationAccuracy
        self.mapTileData = mapTileData
        self.deletedAt = deletedAt
        self.isArchived = isArchived
        self.provenanceRaw = provenance.rawValue
        self.subcontractorID = subcontractorID
    }
}
