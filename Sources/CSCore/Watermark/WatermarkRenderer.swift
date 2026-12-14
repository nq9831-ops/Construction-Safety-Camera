import CoreGraphics
import CoreText
import Foundation

/// 把水印字段烧录进画面。无状态、纯函数：同样的图、字段与版式必得同样的像素。
///
/// 只用 Core Graphics + Core Text，不依赖 UIKit——`CSCore` 要能在 macOS 测试目标里
/// 直接跑，也要能在 App 后台任务里渲染。
public enum WatermarkRenderer {

    /// 在 `image` 的副本上叠加水印并返回新图；调用方持有的 `image` 不会被修改。
    ///
    /// - Parameters:
    ///   - image: 纯净原图（`Documents/Photos/original/`），水印只落在副本上。
    ///   - fields: 按绘制顺序给出的字段，空值行自动跳过。
    ///   - layout: 位置、字号、底衬与边距。
    /// - Returns: 新画布上的合成图。没有任何可绘制内容（字段全空、或画布小到放不下一行）
    ///   时原样返回 `image`——此时输出与原图像素一致。
    public static func render(
        image: CGImage,
        fields: [WatermarkField],
        layout: WatermarkLayout
    ) -> CGImage {
        let canvasWidth = image.width
        let canvasHeight = image.height
        guard canvasWidth > 0, canvasHeight > 0 else { return image }

        let width = CGFloat(canvasWidth)
        let height = CGFloat(canvasHeight)
        let fontSize = layout.resolvedFontSize
        let lineHeight = layout.resolvedLineHeight()
        let inset = layout.resolvedHorizontalInset(forWidth: width)

        // 0) 按布局指定的字段顺序筛选／排序。
        //    `nil` 沿用传入顺序（存量行为）；空数组表示一个字段都不画。
        let orderedFields: [WatermarkField]
        if let fieldOrder = layout.fieldOrder {
            let rank = Dictionary(
                fieldOrder.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            orderedFields = fields
                .filter { rank[$0.label] != nil }
                .sorted { (rank[$0.label] ?? 0) < (rank[$1.label] ?? 0) }
        } else {
            orderedFields = fields
        }

        // 1) 有效行按可用高度截断，保证底衬不溢出画面。
        let texts = orderedFields.filter { !$0.isEmpty }.map(\.displayText)
        let usableHeight = height - inset * 2
        guard lineHeight > 0, usableHeight >= lineHeight else { return image }
        let maxLines = max(0, Int(usableHeight / lineHeight))
        let visibleTexts = Array(texts.prefix(maxLines))
        guard !visibleTexts.isEmpty else { return image }

        let backdropWidth = width - inset * 2
        guard backdropWidth > 0 else { return image }

        // 2) 新画布：先铺原图，后续叠加都落在副本上。
        guard let context = CGContext(
            data: nil,
            width: canvasWidth,
            height: canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 3) 底衬：高度 = 行数 × 行高，宽度随画幅自适应。
        let blockHeight = CGFloat(visibleTexts.count) * lineHeight
        let backdropY = layout.position == .top ? (height - inset - blockHeight) : inset
        let backdrop = CGRect(x: inset, y: backdropY, width: backdropWidth, height: blockHeight)

        let opacity = min(max(layout.backdropOpacity, 0), 1)
        if opacity > 0 {
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: CGFloat(opacity)))
            let radius = min(WatermarkLayout.cornerRadius, blockHeight / 2)
            context.addPath(CGPath(
                roundedRect: backdrop,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            ))
            context.fillPath()
        }

        // 4) 白字逐行绘制。CGContext 原点在左下，top 位置已在 backdropY 里换算过。
        let font = makeFont(size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ]
        let textInset = min(8, inset)
        let availableTextWidth = max(1, backdropWidth - textInset * 2)

        for (index, text) in visibleTexts.enumerated() {
            let line = makeLine(
                text: text,
                attributes: attributes,
                availableWidth: availableTextWidth
            )
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

            // 槽内垂直居中：第 index 行的槽自上而下排，基线 = 槽中心 - (ascent - descent) / 2。
            let slotCenterY = backdrop.maxY - (CGFloat(index) + 0.5) * lineHeight
            context.textPosition = CGPoint(
                x: backdrop.minX + textInset,
                y: slotCenterY - (ascent - descent) / 2
            )
            CTLineDraw(line, context)
        }

        return context.makeImage() ?? image
    }

    // MARK: - 文本

    /// 系统字体（含中文回退），不经过 UIKit。
    private static func makeFont(size: CGFloat) -> CTFont {
        if let systemFont = CTFontCreateUIFontForLanguage(.system, size, nil) {
            return systemFont
        }
        return CTFontCreateWithName("PingFang SC" as CFString, size, nil)
    }

    /// 建一行文本；超宽时用省略号截断，保证长文案不越界、不崩。
    private static func makeLine(
        text: String,
        attributes: [NSAttributedString.Key: Any],
        availableWidth: CGFloat
    ) -> CTLine {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: attributes)
        )
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard width > Double(availableWidth) else { return line }

        let token = CTLineCreateWithAttributedString(
            NSAttributedString(string: "…", attributes: attributes)
        )
        if let truncated = CTLineCreateTruncatedLine(line, Double(availableWidth), .end, token) {
            return truncated
        }
        // 兜底：可用宽度连省略号都放不下时手写前缀截断，绝不放弃绘制。
        return CTLineCreateWithAttributedString(NSAttributedString(
            string: truncatedPrefix(of: text, fitting: availableWidth, attributes: attributes),
            attributes: attributes
        ))
    }

    /// 二分找最长可容纳前缀，尾部补省略号。
    private static func truncatedPrefix(
        of text: String,
        fitting width: CGFloat,
        attributes: [NSAttributedString.Key: Any]
    ) -> String {
        let characters = Array(text)
        var low = 0
        var high = characters.count
        while low < high {
            let mid = (low + high + 1) / 2
            let candidate = String(characters[0..<mid]) + "…"
            let candidateWidth = CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(
                    NSAttributedString(string: candidate, attributes: attributes)
                ),
                nil, nil, nil
            )
            if candidateWidth <= Double(width) {
                low = mid
            } else {
                high = mid - 1
            }
        }
        guard low > 0 else { return "…" }
        return String(characters[0..<low]) + "…"
    }
}
