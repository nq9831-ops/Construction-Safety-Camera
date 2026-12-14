import Foundation
import SwiftData

/// 水印字段的取值来源。决定该字段是自动带入、需要输入，还是允许留空。
public enum WatermarkFieldSource: String, CaseIterable, Sendable {
    /// 系统时间
    case system
    /// 定位坐标
    case gps
    /// 用户配置中的工程名 / 拍摄人
    case userProfile = "user_profile"
    /// 拍摄前由用户输入（检查项、备注）
    case userInput = "user_input"
    /// 天气：在线取当日缓存，离线由用户当日单次选择
    case weather
}

/// 模板中的一条字段规则。渲染水印时按 `sortOrder` 依次绘制。
@Model
public final class WatermarkRule {
    @Attribute(.unique) public var id: String
    public var fieldKey: String
    public var label: String
    public var sourceRaw: String
    public var isRequired: Bool
    public var sortOrder: Int

    public var template: Template?

    public var source: WatermarkFieldSource {
        get { WatermarkFieldSource(rawValue: sourceRaw) ?? .userInput }
        set { sourceRaw = newValue.rawValue }
    }

    public init(
        id: String = UUID().uuidString,
        fieldKey: String,
        label: String,
        source: WatermarkFieldSource,
        isRequired: Bool,
        sortOrder: Int
    ) {
        self.id = id
        self.fieldKey = fieldKey
        self.label = label
        self.sourceRaw = source.rawValue
        self.isRequired = isRequired
        self.sortOrder = sortOrder
    }
}
