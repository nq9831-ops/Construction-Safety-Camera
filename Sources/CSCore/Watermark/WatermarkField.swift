import Foundation

/// 水印上的一行字段：左列标签 + 右列值，表单回执式排版（ui-design §9.4）。
///
/// 字段是渲染输入，不是持久化模型——持久化的模板规则见 `WatermarkRule`，
/// 拍摄时按规则取值后组装成 `WatermarkField` 交给 `WatermarkRenderer`。
public struct WatermarkField: Sendable, Equatable, Hashable {

    /// 左列标签，例如「拍摄时间」。允许为空，为空时只画值。
    public var label: String

    /// 右列值，例如「2025-03-18 09:24」。空白值视为无内容，整行跳过。
    public var value: String

    public init(label: String = "", value: String = "") {
        self.label = label
        self.value = value
    }

    /// 去掉首尾空白（含换行）后的值。
    public var trimmedValue: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去掉首尾空白（含换行）后的标签。
    public var trimmedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 空值判定：值缺内容即为空行，渲染时不占高度、不画底衬。
    ///
    /// 只有标签没有值的行同样视为空——水印是「标签：值」的回执，
    /// 出现裸标签会让整块底衬出现无意义的空档。
    public var isEmpty: Bool {
        trimmedValue.isEmpty
    }

    /// 实际绘制到画布上的文本：有标签时为「标签  值」，无标签时只有值。
    public var displayText: String {
        let label = trimmedLabel
        let value = trimmedValue
        guard !label.isEmpty else { return value }
        guard !value.isEmpty else { return label }
        return label + "  " + value
    }
}
