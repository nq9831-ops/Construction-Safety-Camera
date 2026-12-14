import Foundation
import SwiftData

/// 用户配置（单例）。
///
/// **不存 `projectName`**：PRD §4.3 原设计是"项目名称来自用户配置的单值字段"，
/// 但 `docs/architecture.md` 第 4.1 节已把它修正为 `Project` / `Site` 独立实体
/// （单值字符串无法承载"多工程"与"照片可在工程间移动"）。这里只保留
/// `defaultProjectId` 作为拍摄时的默认选中项，工程名一律引用 `Project` 实体，
/// 避免同一事实存两份而互相漂移。
@Model
public final class UserProfile {
    /// 固定单例标识。整个库只应存在一条。
    public static let singletonId = "user-profile-singleton"

    @Attribute(.unique) public var id: String
    public var inspectorName: String
    public var faceIdEnabled: Bool
    /// 拍摄时默认选中的工程。为 nil 表示未设置，拍摄前必须选定。
    public var defaultProjectId: String?

    /// 水印字段的选择与顺序（按 `WatermarkFieldCatalog.labels` 里的 label）。
    ///
    /// `nil` = 全部字段按默认顺序（老用户的存量行为不变）；空数组 = 一个都不画。
    /// 存成数组而不是 Set：顺序就是版面顺序，丢了这个信息就再也排不回去。
    public var watermarkFieldKeys: [String]?

    public init(
        id: String = UserProfile.singletonId,
        inspectorName: String = "",
        faceIdEnabled: Bool = false,
        defaultProjectId: String? = nil,
        watermarkFieldKeys: [String]? = nil
    ) {
        self.id = id
        self.inspectorName = inspectorName
        self.faceIdEnabled = faceIdEnabled
        self.defaultProjectId = defaultProjectId
        self.watermarkFieldKeys = watermarkFieldKeys
    }
}
