import Foundation
import CoreGraphics

/// 取景器上水印预览的尺寸换算。
///
/// 为什么需要换算而不是照搬比例：真实水印按画幅烧录——4032 宽的原图上字号 41pt，
/// 折算到 390pt 宽的取景器只有约 4pt，用户什么也看不见。
///
/// 所以预览是**近似预览**：保持水印的位置（顶/底）、行序与左右内边距，
/// 字号取一个在这个屏幕上能读清的值。用户感受到的是「水印落在哪里、有几行、多长」，
/// 而不是逐像素对齐——后者在手机屏幕尺寸上做不到，也没必要。
public struct WatermarkPreviewMetrics: Equatable, Sendable {

    /// 取景器的朝向。决定水印能占多宽——横屏时一条长文案横跨整个画面会遮住主体。
    public enum Orientation: Sendable, Equatable {
        case portrait
        case landscape
    }

    /// 预览字号下限。低于这个值，中文在 Retina 屏上已经糊成一条线。
    public static let minimumReadableFontSize: CGFloat = 10

    public let fontSize: CGFloat
    public let lineHeight: CGFloat
    public let horizontalInset: CGFloat
    public let position: WatermarkLayout.Position
    public let fieldOrder: [String]?
    /// 由预览尺寸自动推导，不需要调用方传。
    public let orientation: Orientation
    /// 水印块的最大宽度：竖屏给 90%，横屏给 50%——横屏时画面横向更长，
    /// 水印若按 90% 铺开，一条「检查项」长文案会从左边一直拉到右边。
    public let maxLineWidth: CGFloat
    /// 底衬不透明度，跟随用户的样式设置。
    public let backdropOpacity: Double

    public init(layout: WatermarkLayout, previewSize: CGSize) {
        let width = max(previewSize.width, 0)
        let isLandscape = previewSize.width > previewSize.height
        orientation = isLandscape ? .landscape : .portrait

        guard width > 0 else {
            fontSize = Self.minimumReadableFontSize
            lineHeight = Self.minimumReadableFontSize * WatermarkLayout.defaultLineHeightRatio
            horizontalInset = 12
            position = layout.position
            fieldOrder = layout.fieldOrder
            maxLineWidth = 0
            backdropOpacity = layout.resolvedBackdropOpacity
            return
        }

        // 按「预览宽度相对 1080 参考宽」缩放，但不低于可读下限。
        let scaled = layout.resolvedFontSize * (width / WatermarkLayout.referenceWidth)
        fontSize = max(scaled, Self.minimumReadableFontSize)
        lineHeight = fontSize * WatermarkLayout.defaultLineHeightRatio
        // 与渲染器同一套内边距规则，保证预览里水印贴边的感觉一致。
        horizontalInset = layout.resolvedHorizontalInset(forWidth: width)
        position = layout.position
        fieldOrder = layout.fieldOrder
        maxLineWidth = width * (isLandscape ? 0.5 : 0.9)
        backdropOpacity = layout.resolvedBackdropOpacity
    }

    /// 预览最多显示几行正文。
    ///
    /// 真机实测：七行满不透明度压在取景器左下，占掉近三分之一高度，把正在拍的画面挡住。
    /// 预览的职责是「确认字段落在哪」，不是复刻成品——两行足够（时间 + 检查项），
    /// 其余收成一行计数。
    public static let previewLineLimit = 2

    /// 把完整行列表压成预览用的短列表。
    ///
    /// 超过 `previewLineLimit` 时追加一行「… 其余 N 项」：
    /// 用户知道还有内容，但不会被七行字埋掉。
    public static func previewLines(from lines: [String]) -> [String] {
        guard lines.count > previewLineLimit else { return lines }
        let hidden = lines.count - previewLineLimit
        return Array(lines.prefix(previewLineLimit)) + ["… 其余 \(hidden) 项"]
    }
}
