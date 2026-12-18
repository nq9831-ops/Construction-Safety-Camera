import Foundation
import CoreGraphics

/// 取景器上水印预览的尺寸换算。
///
/// **同源原则（所见即所得）**：预览的字号、行高、内边距全部来自
/// `WatermarkLayout.scaledForImageWidth(成图像素宽)`——与成图渲染前的放大调用
/// 是同一个函数、同一套公式，再按「显示宽 ÷ 像素宽」等比缩到取景框。
/// 屏上看到的就是成图的等比版：位置、行序、行宽比、行数全一致。
///
/// 预览必须画在**成片的完整画幅**里（取景器按成片比例留黑边），而不是铺满屏幕的
/// 裁切画面上：铺满裁切时成片的左缘 / 下缘在屏幕之外，贴着成片边缘的水印无论
/// 摆在哪里都对不上（横屏真机复现）。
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
    /// 文字可用的最大行宽 = 底衬宽 − 两侧文字内缩（与渲染器 `availableTextWidth` 同公式）。
    public let maxLineWidth: CGFloat
    /// 底衬不透明度，跟随用户的样式设置。
    public let backdropOpacity: Double
    /// 状态大字的字号与行高（渲染器：字号 ×2、行高 1.25 倍字号）。
    public let statusFontSize: CGFloat
    public let statusLineHeight: CGFloat
    /// 底衬内的文字内缩（渲染器的 `min(8, inset)`，按同一比例缩放）。
    public let textInset: CGFloat
    /// 底衬宽度 = 画幅宽 − 左右 inset。
    public let backdropWidth: CGFloat

    /// 按显示宽度换算（预览宽即画幅宽时使用）。
    public init(layout: WatermarkLayout, previewSize: CGSize) {
        let width = max(previewSize.width, 0)
        let height = max(previewSize.height, 0)
        orientation = width > height ? .landscape : .portrait
        position = layout.position
        fieldOrder = layout.fieldOrder
        backdropOpacity = layout.resolvedBackdropOpacity

        guard width > 0 else {
            fontSize = 0
            lineHeight = 0
            horizontalInset = 0
            maxLineWidth = 0
            statusFontSize = 0
            statusLineHeight = 0
            textInset = 0
            backdropWidth = 0
            return
        }

        // 等比因子 = 预览宽 / 参考宽——与成图的放大因子是同一公式。
        // 不用 scaledForImageWidth：它「只放大不缩小」（max(1,…)），
        // 预览在窄屏上拿到的仍是未缩字号（24pt），不是成图的等比版。
        let factor = width / WatermarkLayout.referenceWidth
        fontSize = layout.resolvedFontSize * factor
        lineHeight = layout.resolvedLineHeight() * factor
        horizontalInset = layout.resolvedHorizontalInset(forWidth: width)
        backdropWidth = max(0, width - horizontalInset * 2)
        textInset = 0
        maxLineWidth = backdropWidth
        statusFontSize = fontSize * 2
        statusLineHeight = statusFontSize * 1.25
    }

    /// 与成图渲染器**逐项同源**的换算：`imageSize` 是成片的像素尺寸，
    /// `displaySize` 是成片在取景器里的显示尺寸（点）。
    ///
    /// 入库时渲染前调用的是 `layout.scaledForImageWidth(成片宽)`，这里做同一件事，
    /// 再乘「显示宽 ÷ 像素宽」。左右 inset、文字内缩、状态行高因此与成片严格成比例。
    public init(layout: WatermarkLayout, imageSize: CGSize, displaySize: CGSize) {
        let imageWidth = max(imageSize.width, 0)
        let imageHeight = max(imageSize.height, 0)
        let displayWidth = max(displaySize.width, 0)
        let displayHeight = max(displaySize.height, 0)
        orientation = displayWidth > displayHeight ? .landscape : .portrait
        position = layout.position
        fieldOrder = layout.fieldOrder
        backdropOpacity = layout.resolvedBackdropOpacity

        guard imageWidth > 0, imageHeight > 0, displayWidth > 0, displayHeight > 0 else {
            fontSize = 0
            lineHeight = 0
            horizontalInset = 0
            maxLineWidth = 0
            statusFontSize = 0
            statusLineHeight = 0
            textInset = 0
            backdropWidth = 0
            return
        }

        let scaled = layout.scaledForImageWidth(imageWidth)
        let ratio = displayWidth / imageWidth
        fontSize = scaled.resolvedFontSize * ratio
        statusFontSize = scaled.resolvedStatusFontSize * ratio
        statusLineHeight = scaled.resolvedStatusLineHeight * ratio
        lineHeight = scaled.resolvedLineHeight() * ratio
        let insetPixels = scaled.resolvedHorizontalInset(forWidth: imageWidth)
        horizontalInset = insetPixels * ratio
        textInset = min(8, insetPixels) * ratio
        backdropWidth = max(0, displayWidth - horizontalInset * 2)
        maxLineWidth = max(0, backdropWidth - textInset * 2)
    }

    /// 可见行数上限：与渲染器同一公式（可用高度 / 行高）。
    public func maxVisibleLines(canvasHeight: CGFloat) -> Int {
        maxVisibleLines(canvasHeight: canvasHeight, hasStatusLine: false)
    }

    /// 可见行数上限，与渲染器逐字一致：
    /// `(画幅高 − 上下 inset − 状态行高) / 行高`。没有状态大字时状态行高为 0。
    public func maxVisibleLines(canvasHeight: CGFloat, hasStatusLine: Bool) -> Int {
        guard lineHeight > 0 else { return 0 }
        let statusHeight = hasStatusLine ? statusLineHeight : 0
        let usable = canvasHeight - horizontalInset * 2 - statusHeight
        guard usable >= lineHeight else { return 0 }
        return max(0, Int(usable / lineHeight))
    }
}
