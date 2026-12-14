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

    /// 预览字号下限。低于这个值，中文在 Retina 屏上已经糊成一条线。
    public static let minimumReadableFontSize: CGFloat = 10

    public let fontSize: CGFloat
    public let lineHeight: CGFloat
    public let horizontalInset: CGFloat
    public let position: WatermarkLayout.Position
    public let fieldOrder: [String]?

    public init(layout: WatermarkLayout, previewSize: CGSize) {
        let width = max(previewSize.width, 0)
        guard width > 0 else {
            fontSize = Self.minimumReadableFontSize
            lineHeight = Self.minimumReadableFontSize * WatermarkLayout.defaultLineHeightRatio
            horizontalInset = 12
            position = layout.position
            fieldOrder = layout.fieldOrder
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
    }
}
