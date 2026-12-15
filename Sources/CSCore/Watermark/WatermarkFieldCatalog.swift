import Foundation

/// 水印可选字段清单。
///
/// 与 `WatermarkField.label` **逐字一致**——`WatermarkLayout.fieldOrder` 就是按 label
/// 匹配的（见 `WatermarkRenderer` 第 0 步）。所以这份清单不能各写各的：改文案必须
/// 同步改这里，否则用户勾了「时间」而渲染时匹配不上，水印会静默少一行。
///
/// 为什么用 label 而不是新增 `key` 字段：`WatermarkField` 是渲染输入、不是持久化模型，
/// 为它加一个只有排序用的键会同时污染构造函数与所有既有调用点。真要做稳定键，
/// 应该和 `WatermarkRule.fieldKey` 一起改，那是另一件事。
public enum WatermarkFieldCatalog {

    /// 全部可选字段，按默认顺序排列。
    public static let labels: [String] = [
        "时间",
        "工程",
        "地点",
        "位置",
        "栏目",
        "检查项",
        "拍摄人",
        "海拔",
        "方位角",
        "天气",
    ]

    /// 整理用户配置：去掉未知项、去重、保持给定顺序。
    ///
    /// - Parameter stored: 用户保存的字段顺序；`nil` 表示「全用默认」。
    /// - Returns: 可直接交给 `WatermarkLayout(fieldOrder:)` 的数组；
    ///   用户把全部字段都关掉时返回空数组（渲染器会原样返回原图）。
    public static func sanitized(_ stored: [String]?) -> [String]? {
        guard let stored else { return nil }
        var seen = Set<String>()
        return stored.filter { label in
            guard labels.contains(label), !seen.contains(label) else { return false }
            seen.insert(label)
            return true
        }
    }
}
