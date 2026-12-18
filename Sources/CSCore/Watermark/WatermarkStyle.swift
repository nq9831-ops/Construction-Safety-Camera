import CoreGraphics
import Foundation

/// 用户自定义的水印样式，是「字号、颜色、透明度、位置、自定义文案」这组可调项的
/// **可持久化快照**。
///
/// 为什么不直接存 `WatermarkLayout`：版式里还有 `fontSize`、`lineHeight`、
/// `horizontalInset` 这些按画幅计算出来的中间量，存下来会在换机型/换画幅之后
/// 变成过期数值。这里只留用户真正在面板上调的那几项，其余每次渲染时按画幅重算。
///
/// 落盘形态是一段 JSON（`UserProfile.watermarkStyleJSON`）：一次加四个配置项，
/// 逐项加列会让 `UserProfile` 的列数随需求线性膨胀；一段 JSON 以后加字段
/// 也不用再动 SwiftData schema。代价是坏数据要靠 `decoded(from:)` 兜底。
public struct WatermarkStyle: Sendable, Equatable, Codable {

    /// 字号倍数，相对 `WatermarkLayout.defaultFontSize`。
    public var fontScale: CGFloat

    /// 文字颜色，`#RRGGBB`。
    public var textColorHex: String

    /// 底衬不透明度，0…1。
    public var backdropOpacity: Double

    /// 自定义文案行，追加在字段之后。
    public var extraLines: [String]

    /// 水印贴哪一侧。
    public var position: WatermarkLayout.Position

    /// 首行状态大字的自定义文字（如「整改中」「停工」）。
    ///
    /// `nil` 或空白 = 沿用默认规则（有工程写「施工中」，没工程写「未命名工程」）。
    /// 这是 JSON 里的可选键，旧版本存下来的样式串没有它也能正常解码。
    public var statusTitle: String?

    public init(
        fontScale: CGFloat = WatermarkLayout.defaultFontScale,
        textColorHex: String = WatermarkLayout.defaultTextColorHex,
        backdropOpacity: Double = WatermarkLayout.defaultBackdropOpacity,
        extraLines: [String] = [],
        position: WatermarkLayout.Position = .bottom,
        statusTitle: String? = nil
    ) {
        self.fontScale = fontScale
        self.textColorHex = textColorHex
        self.backdropOpacity = backdropOpacity
        self.extraLines = extraLines
        self.position = position
        self.statusTitle = statusTitle
    }

    /// 从现成版式里取出样式（保存时用）。
    public init(layout: WatermarkLayout) {
        self.init(
            fontScale: layout.fontScale,
            textColorHex: layout.textColorHex,
            backdropOpacity: layout.backdropOpacity,
            extraLines: layout.extraLines,
            position: layout.position,
            statusTitle: layout.statusTitle
        )
    }

    /// 把样式套到版式上。字段顺序等非样式项原样保留。
    public func applied(to layout: WatermarkLayout) -> WatermarkLayout {
        var styled = layout
        styled.fontScale = fontScale
        styled.textColorHex = textColorHex
        styled.backdropOpacity = backdropOpacity
        styled.extraLines = extraLines
        styled.position = position
        // 空白视为未设置，交给调用方的默认状态规则；非空白才覆盖。
        if let statusTitle, !statusTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            styled.statusTitle = statusTitle
        }
        return styled
    }

    /// 编码成 JSON 字符串；理论上不会失败（字段都是平凡 Codable 类型），
    /// 返回可选是为了让调用方能明确处理失败而不用 `try!`。
    public func encodedJSON() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 解码；`nil`、空串、坏 JSON、缺字段一律退回默认样式。
    ///
    /// 这里绝不能让 App 起不来：一个配置串坏了，最坏结果应该是「水印恢复默认」，
    /// 而不是拍摄界面白屏。
    public static func decoded(from json: String?) -> WatermarkStyle {
        guard
            let json,
            let data = json.data(using: .utf8),
            let style = try? JSONDecoder().decode(WatermarkStyle.self, from: data)
        else {
            return WatermarkStyle()
        }
        return style
    }
}
