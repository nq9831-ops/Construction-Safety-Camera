import CoreGraphics
import Foundation

/// 水印的排版参数。默认值对齐 ui-design §9.4：字号 caption 11pt、行高 1.4、
/// 底衬纯黑 60%（`watermarkBG`，§2.1）、圆角 6。
///
/// 参数单位是「画布点」——对像素图而言 1 点 = 1 像素。大尺寸原图（12MP 级）
/// 由调用方按画幅放大 `fontSize` / `lineHeight`，渲染器不隐式缩放。
public struct WatermarkLayout: Sendable, Equatable {

    /// 水印贴在画面的哪一侧。
    public enum Position: String, Sendable, Equatable, CaseIterable, Codable {
        /// 画面顶部（贴取景器上沿）
        case top
        /// 画面底部（贴取景器下沿，MVP 默认）
        case bottom
    }

    /// 默认字号：24pt @1080 参考宽 ≈ 画宽 2.2%。
    ///
    /// 为什么不是 ui-design §2.2 的 caption 11：那是 UI 文字阶梯。水印是烧进
    /// 画面的成图内容，参照系是工程相机的成品量级（样例图行字号 ≈ 画宽 2.2%）。
    /// 11pt@1080 → 4032 宽成图 41pt、390 屏等比预览仅 4pt——物理上不可读，
    /// 预览只能靠「可读下限」硬抬字号，看到的不再是成图的等比版。
    /// 24pt：成图 ≈ 90pt（2.2%）、屏上等比 ≈ 8.7pt 可读——预览才能走纯等比同源。
    public static let defaultFontSize: CGFloat = 24

    /// 默认底衬不透明度：**0（不画底衬）**。
    ///
    /// 用户要求出厂状态不带黑色底衬，水印直接压在画面上；需要底衬的用户在
    /// 「水印样式」里自己拉。「取证强化」模板仍自带 0.78 的实底衬。
    public static let defaultBackdropOpacity: Double = 0

    /// 默认字号倍数：1.0 表示不缩放（存量行为）。
    public static let defaultFontScale: CGFloat = 1.0

    /// 字号倍数的允许区间。UI 的滑块也按这个区间，超出的存值一律夹回。
    ///
    /// 0.5 以下是糊线，2.0 以上一行只剩几个字——两头都没有取证价值，
    /// 所以「夹取」不是防御性冗余，是产品边界。
    public static let fontScaleRange: ClosedRange<CGFloat> = 0.5 ... 2.0

    /// 默认文字颜色：纯白（与原渲染器硬编码的白字一致）。
    public static let defaultTextColorHex: String = "#FFFFFF"

    /// 行高倍数：ui-design §9.4 定 1.4。
    public static let defaultLineHeightRatio: CGFloat = 1.4

    /// 底衬圆角（ui-design §2.3 小控件圆角 6）。
    public static let cornerRadius: CGFloat = 6

    /// 位置，默认底部。
    public var position: Position

    /// 字号，点。<= 0 时按 `defaultFontSize` 兜底。
    public var fontSize: CGFloat

    /// 底衬不透明度，0…1，默认 0（不画底衬）。
    public var backdropOpacity: Double

    /// 字号倍数，相对 `defaultFontSize`。默认 1.0，生效时夹在 `fontScaleRange`。
    ///
    /// 为什么不直接让用户改 `fontSize`：`fontSize` 是渲染器的绝对点值，还会被
    /// `scaledForImageWidth` 按画幅放大；用户看得懂的是「大一点／小一点」，
    /// 倍数才是不随画幅漂移的那个量。
    public var fontScale: CGFloat

    /// 文字颜色，`#RRGGBB`（`#` 可省）。非法值退回 `defaultTextColorHex`。
    public var textColorHex: String

    /// 用户自定义文案行，按顺序追加在字段之后。空行/纯空白行渲染时丢弃。
    public var extraLines: [String]

    /// 首行状态大字（设计稿 v3 的「施工中」橙金渐变行）。
    ///
    /// 语义是**现场状态**而不是又一个字段：正常拍摄固定「施工中」，未命名工程时
    /// 如实降级为「未命名工程」（见设计稿 01 空态）。字号为字段字号 ×2、加粗、
    /// 横向三停渐变（#FFD60A→#FF9F0A→#FF6B00）。
    ///
    /// 默认 `nil` = 不画状态行，渲染输出与未引入该字段之前逐像素一致（存量测试锚点）。
    public var statusTitle: String?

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
        fieldOrder: [String]? = nil,
        fontScale: CGFloat = WatermarkLayout.defaultFontScale,
        textColorHex: String = WatermarkLayout.defaultTextColorHex,
        extraLines: [String] = [],
        statusTitle: String? = nil
    ) {
        self.position = position
        self.fontSize = fontSize
        self.backdropOpacity = backdropOpacity
        self.horizontalInset = horizontalInset
        self.lineHeight = lineHeight
        self.fieldOrder = fieldOrder
        self.fontScale = fontScale
        self.textColorHex = textColorHex
        self.extraLines = extraLines
        self.statusTitle = statusTitle
    }

    /// 生效的状态行文本：空白视为未设置。
    public var resolvedStatusTitle: String? {
        guard let statusTitle else { return nil }
        let trimmed = statusTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 状态行字号：字段字号 ×2（设计稿 26/12.5 ≈ 2 的量级，取整 2 便于预览同源）。
    public var resolvedStatusFontSize: CGFloat {
        resolvedFontSize * 2
    }

    /// 状态行行高（1.25 倍字号，比字段行更紧凑）。
    public var resolvedStatusLineHeight: CGFloat {
        resolvedStatusFontSize * 1.25
    }

    /// 未乘倍数的字号：显式值优先，<= 0 时按默认字号兜底。
    ///
    /// 单独留出来是因为 `scaledForImageWidth` 要按画幅放大**基准字号**，
    /// 而倍数由 `resolvedFontScale` 在后面统一乘一次——两处都乘就是平方。
    private var baseFontSize: CGFloat {
        fontSize > 0 ? fontSize : WatermarkLayout.defaultFontSize
    }

    /// 生效的字号倍数：非有限值退回 1.0，其余夹在 `fontScaleRange`。
    public var resolvedFontScale: CGFloat {
        guard fontScale.isFinite else { return WatermarkLayout.defaultFontScale }
        return min(
            max(fontScale, WatermarkLayout.fontScaleRange.lowerBound),
            WatermarkLayout.fontScaleRange.upperBound
        )
    }

    /// 生效字号 = 基准字号 × 生效倍数。
    public var resolvedFontSize: CGFloat {
        baseFontSize * resolvedFontScale
    }

    /// 生效底衬不透明度：非有限值退回默认（NaN 传给 CGColor 会让整块底衬消失），
    /// 有限值夹在 0…1。
    public var resolvedBackdropOpacity: Double {
        guard backdropOpacity.isFinite else { return WatermarkLayout.defaultBackdropOpacity }
        return min(max(backdropOpacity, 0), 1)
    }

    /// 生效的文字颜色（规范化为 `#RRGGBB` 大写）；非法值退回默认白。
    public var resolvedTextColorHex: String {
        WatermarkLayout.normalizedHexColor(textColorHex)
            ?? WatermarkLayout.defaultTextColorHex
    }

    /// 生效的文字颜色，交给 Core Text 用。
    public var resolvedTextColor: CGColor {
        WatermarkLayout.cgColor(fromHex: resolvedTextColorHex) ?? WatermarkLayout.defaultTextColor
    }

    /// 生效的自定义文案行：按换行拆开、逐行去首尾空白、丢弃空行。
    public var resolvedExtraLines: [String] {
        extraLines
            .flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// 最终烧录到画面上的文本行：字段（按 `fieldOrder` 筛选排序）+ 自定义文案。
    ///
    /// 渲染器只看这一个函数，测试也只看这一个函数——字段顺序、空值过滤、
    /// 自定义行追加三件事只有一处实现，不会出现「预览对、出图不对」。
    public func resolvedLineTexts(for fields: [WatermarkField]) -> [String] {
        let ordered: [WatermarkField]
        if let fieldOrder {
            let rank = Dictionary(
                fieldOrder.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            ordered = fields
                .filter { rank[$0.label] != nil }
                .sorted { (rank[$0.label] ?? 0) < (rank[$1.label] ?? 0) }
        } else {
            ordered = fields
        }
        return ordered.filter { !$0.isEmpty }.map(\.displayText) + resolvedExtraLines
    }

    /// 默认文字颜色（纯白）。
    public static let defaultTextColor: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// 规范化 `#RRGGBB`：去 `#`、校验 6 位十六进制、转大写；不合法返回 `nil`。
    ///
    /// 只认 6 位 RGB：8 位（含 alpha）与 3 位简写都不收，少一种写法就少一种
    /// 「用户填了却悄悄变样」的可能。
    public static func normalizedHexColor(_ raw: String) -> String? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("#") { body.removeFirst() }
        let digits = Set("0123456789abcdefABCDEF")
        guard body.count == 6, body.allSatisfy({ digits.contains($0) }) else { return nil }
        return "#" + body.uppercased()
    }

    /// `#RRGGBB` → `CGColor`（sRGB）。入参必须已经过 `normalizedHexColor`。
    public static func cgColor(fromHex hex: String) -> CGColor? {
        guard let normalized = normalizedHexColor(hex) else { return nil }
        let body = normalized.dropFirst()
        guard let value = UInt32(body, radix: 16) else { return nil }
        return CGColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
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
        // 放大基准字号，倍数仍留在 `fontScale` 里由 `resolvedFontSize` 乘一次。
        scaled.fontSize = baseFontSize * factor
        scaled.lineHeight = resolvedLineHeight() * factor
        if let inset = horizontalInset {
            scaled.horizontalInset = inset * factor
        }
        return scaled
    }
}
