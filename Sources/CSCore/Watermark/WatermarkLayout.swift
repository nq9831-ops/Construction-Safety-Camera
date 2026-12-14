import CoreGraphics

/// 水印的排版参数。默认值对齐 ui-design §9.4：字号 caption 11pt、行高 1.4、
/// 底衬纯黑 60%（`watermarkBG`，§2.1）、圆角 6。
///
/// 参数单位是「画布点」——对像素图而言 1 点 = 1 像素。大尺寸原图（12MP 级）
/// 由调用方按画幅放大 `fontSize` / `lineHeight`，渲染器不隐式缩放。
public struct WatermarkLayout: Sendable, Equatable {

    /// 水印贴在画面的哪一侧。
    public enum Position: String, Sendable, Equatable, CaseIterable {
        /// 画面顶部（贴取景器上沿）
        case top
        /// 画面底部（贴取景器下沿，MVP 默认）
        case bottom
    }

    /// 默认字号：caption 11pt（ui-design §2.2）。
    public static let defaultFontSize: CGFloat = 11

    /// 默认底衬不透明度：`watermarkBG` 纯黑 60%（ui-design §2.1）。
    public static let defaultBackdropOpacity: Double = 0.6

    /// 行高倍数：ui-design §9.4 定 1.4。
    public static let defaultLineHeightRatio: CGFloat = 1.4

    /// 底衬圆角（ui-design §2.3 小控件圆角 6）。
    public static let cornerRadius: CGFloat = 6

    /// 位置，默认底部。
    public var position: Position

    /// 字号，点。<= 0 时按 `defaultFontSize` 兜底。
    public var fontSize: CGFloat

    /// 底衬不透明度，0…1，默认 0.6。
    public var backdropOpacity: Double

    /// 左右内边距，点。`nil` 表示按画面宽度自适应（宽度的 4%，夹在 12…32 之间）。
    public var horizontalInset: CGFloat?

    /// 行高，点。`nil` 表示按 `fontSize × 1.4` 计算。
    public var lineHeight: CGFloat?

    /// 只画这些字段，并按数组顺序排版（按 `WatermarkField.label` 匹配）。
    ///
    /// - `nil`：沿用调用方传入的字段顺序（存量行为，不受影响）
    /// - 空数组：一个字段都不画
    /// - 含不存在的 label：忽略该项
    ///
    /// 这是 PRD 追加需求「天气、经纬度、施工地点、工程名称、拍摄时间、备注等信息
    /// 自由选择」的最小落点：先把「选哪些、按什么顺序」变成数据，再谈布局树。
    public var fieldOrder: [String]?

    public init(
        position: Position = .bottom,
        fontSize: CGFloat = WatermarkLayout.defaultFontSize,
        backdropOpacity: Double = WatermarkLayout.defaultBackdropOpacity,
        horizontalInset: CGFloat? = nil,
        lineHeight: CGFloat? = nil,
        fieldOrder: [String]? = nil
    ) {
        self.position = position
        self.fontSize = fontSize
        self.backdropOpacity = backdropOpacity
        self.horizontalInset = horizontalInset
        self.lineHeight = lineHeight
        self.fieldOrder = fieldOrder
    }

    /// 生效字号。
    public var resolvedFontSize: CGFloat {
        fontSize > 0 ? fontSize : WatermarkLayout.defaultFontSize
    }

    /// 生效行高：显式值优先，否则按字号 × 1.4。
    public func resolvedLineHeight() -> CGFloat {
        if let lineHeight, lineHeight > 0 { return lineHeight }
        return resolvedFontSize * WatermarkLayout.defaultLineHeightRatio
    }

    /// 生效左右内边距：显式值优先，否则按画面宽度自适应（4%，夹在 12…32）。
    ///
    /// - Parameter width: 画布宽度，点（像素图即像素宽度）。
    public func resolvedHorizontalInset(forWidth width: CGFloat) -> CGFloat {
        if let horizontalInset, horizontalInset >= 0 { return horizontalInset }
        return min(max(width * 0.04, 12), 32)
    }

    /// 参考画幅宽度（点）。1080 是 iPhone 逻辑宽度的量级，
    /// 字号默认值正是在这个尺度下调出来的。
    public static let referenceWidth: CGFloat = 1080

    /// 按画幅放大字号、行高与左右内边距。
    ///
    /// 为什么必须有这一层：渲染器刻意不做隐式缩放（见其文档），而 `.photo`
    /// 预设出的是 4032×3024 —— 11pt 的字铺在 4032px 宽的画面里只占 0.27%，
    /// 真机上就是一条糊线。调用方拿到图之后先调这个方法，再交给渲染器。
    ///
    /// 只放大不缩小：低于参考宽时保持原字号，否则缩略图上会小到不可读。
    public func scaledForImageWidth(_ width: CGFloat) -> WatermarkLayout {
        guard width > 0 else { return self }
        let factor = max(1, width / WatermarkLayout.referenceWidth)
        guard factor > 1.0001 else { return self }

        var scaled = self
        scaled.fontSize = resolvedFontSize * factor
        scaled.lineHeight = resolvedLineHeight() * factor
        if let inset = horizontalInset {
            scaled.horizontalInset = inset * factor
        }
        return scaled
    }
}
