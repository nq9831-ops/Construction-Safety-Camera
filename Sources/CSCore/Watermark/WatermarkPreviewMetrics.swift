import Foundation
import CoreGraphics

/// 取景器上水印预览的尺寸换算。
///
/// **同源原则（v3 所见即所得）**：预览的字号、行高、内边距全部来自
/// `WatermarkLayout.scaledForImageWidth(预览宽)`——与成图渲染前的放大调用
/// 是同一个函数、同一套公式。屏上看到的就是成图的等比版：位置、行序、
/// 行宽比、断行、行数全一致。
///
/// 前提是成图字号量级足够大（`WatermarkLayout.defaultFontSize` 24 ≈ 画宽
/// 2.2%）：等比缩小到 390pt 屏上仍有 ~8.7pt 可读。早期 11pt 时代做不到这一点，
/// 预览只能做「近似预览 + 可读下限硬抬字号」——那就不是所见即所得。
public struct WatermarkPreviewMetrics: Equatable, Sendable {

    /// 取景器的朝向。决定水印可用的整行宽度。
    public enum Orientation: Sendable, Equatable {
        case portrait
        case landscape
    }

    public let fontSize: CGFloat
    public let lineHeight: CGFloat
    public let horizontalInset: CGFloat
    public let position: WatermarkLayout.Position
    public let fieldOrder: [String]?
    /// 由预览尺寸自动推导，不需要调用方传。
    public let orientation: Orientation
    /// 水印块的最大宽度 = 画幅宽 − 左右 inset（与渲染器 backdropWidth 同公式）。
    public let maxLineWidth: CGFloat
    /// 底衬不透明度，跟随用户的样式设置。
    public let backdropOpacity: Double

    public init(layout: WatermarkLayout, previewSize: CGSize) {
        let width = max(previewSize.width, 0)
        let height = max(previewSize.height, 0)
        let isLandscape = width > height
        orientation = isLandscape ? .landscape : .portrait

        guard width > 0 else {
            fontSize = 0
            lineHeight = 0
            horizontalInset = 0
            position = layout.position
            fieldOrder = layout.fieldOrder
            maxLineWidth = 0
            backdropOpacity = layout.resolvedBackdropOpacity
            return
        }

        // 等比因子 = 预览宽 / 参考宽——与成图的放大因子是同一公式。
        // 不用 scaledForImageWidth：它「只放大不缩小」（max(1,…)），
        // 预览在窄屏上拿到的仍是未缩字号（24pt），不是成图的等比版。
        let factor = width / WatermarkLayout.referenceWidth
        fontSize = layout.resolvedFontSize * factor
        lineHeight = layout.resolvedLineHeight() * factor
        horizontalInset = layout.resolvedHorizontalInset(forWidth: width)
        position = layout.position
        fieldOrder = layout.fieldOrder
        maxLineWidth = max(0, width - horizontalInset * 2)
        backdropOpacity = layout.resolvedBackdropOpacity
    }

    /// 可见行数上限：与渲染器同一公式（可用高度 / 行高）。
    /// 预览用它截断行——「预览 7 行存 5 行」的裂缝从源头消失。
    public func maxVisibleLines(canvasHeight: CGFloat) -> Int {
        guard lineHeight > 0 else { return 0 }
        let usable = canvasHeight - horizontalInset * 2
        guard usable >= lineHeight else { return 0 }
        return max(0, Int(usable / lineHeight))
    }
}
