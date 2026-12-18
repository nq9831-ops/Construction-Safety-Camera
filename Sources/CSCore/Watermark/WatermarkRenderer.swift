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
    ///   - qrPayload: 防伪载荷（通常是原图哈希）。非空时在画幅的**另一侧**角上
    ///     画一枚二维码；`nil` 或空串则不画——此时输出与不带二维码时逐像素一致。
    /// - Returns: 新画布上的合成图。没有任何可绘制内容（字段全空、或画布小到放不下一行）
    ///   时原样返回 `image`——此时输出与原图像素一致。
    public static func render(
        image: CGImage,
        fields: [WatermarkField],
        layout: WatermarkLayout,
        qrPayload: String? = nil,
        mapTile: CGImage? = nil
    ) -> CGImage {
        let canvasWidth = image.width
        let canvasHeight = image.height
        guard canvasWidth > 0, canvasHeight > 0 else { return image }

        let width = CGFloat(canvasWidth)
        let height = CGFloat(canvasHeight)
        let fontSize = layout.resolvedFontSize
        let lineHeight = layout.resolvedLineHeight()
        let inset = layout.resolvedHorizontalInset(forWidth: width)

        // 1) 选行、排序、追加自定义文案，全部交给版式层（单一实现）。
        //    然后按可用高度截断，保证底衬不溢出画面。
        let texts = layout.resolvedLineTexts(for: fields)
        let statusText = layout.resolvedStatusTitle
        let statusLineHeight = layout.resolvedStatusLineHeight
        let statusHeight: CGFloat = statusText == nil ? 0 : statusLineHeight
        let usableHeight = height - inset * 2
        guard lineHeight > 0, usableHeight >= lineHeight else { return image }
        let maxLines = max(0, Int((usableHeight - statusHeight) / lineHeight))
        let visibleTexts = Array(texts.prefix(maxLines))
        // 有二维码要画时不算「无内容」——否则只有二维码的图会被整张跳过。
        let trimmedQR = (qrPayload ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQR = !trimmedQR.isEmpty
        guard !visibleTexts.isEmpty || hasQR || statusText != nil else { return image }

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

        // 3) 底衬：高度 = 状态行高 + 行数 × 行高，宽度随画幅自适应。
        //    只有二维码、没有任何文字行时不画底衬——一个高度为 0 的框没有意义。
        let blockHeight = statusHeight + CGFloat(visibleTexts.count) * lineHeight
        let backdropY = layout.position == .top ? (height - inset - blockHeight) : inset
        let backdrop = CGRect(x: inset, y: backdropY, width: backdropWidth, height: blockHeight)

        let opacity = layout.resolvedBackdropOpacity
        if opacity > 0, blockHeight > 0 {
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

        // 4) 文字逐行绘制。CGContext 原点在左下，top 位置已在 backdropY 里换算过。
        let font = makeFont(size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): layout.resolvedTextColor,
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

            // 槽内垂直居中：状态行占最上面的槽，字段行依次往下排。
            let slotCenterY = backdrop.maxY - statusHeight - (CGFloat(index) + 0.5) * lineHeight
            context.textPosition = CGPoint(
                x: backdrop.minX + textInset,
                y: slotCenterY - (ascent - descent) / 2
            )
            CTLineDraw(line, context)
        }

        // 4.5) 状态大字：块内最上面一行，橙金渐变（#FFD60A→#FF9F0A→#FF6B00）。
        //      渐变经文字蒙版合成——CoreText 只能单色绘制，灰度蒙版 + 渐变图
        //      是不引入 UIKit 时的唯一同源画法。
        if let statusText {
            let statusFont = makeBoldFont(size: layout.resolvedStatusFontSize)
            let statusAttributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): statusFont,
            ]
            let statusLine = makeLine(
                text: statusText,
                attributes: statusAttributes,
                availableWidth: availableTextWidth
            )
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let statusWidth = CTLineGetTypographicBounds(statusLine, &ascent, &descent, &leading)
            let slotCenterY = backdrop.maxY - 0.5 * statusLineHeight
            let origin = CGPoint(
                x: backdrop.minX + textInset,
                y: slotCenterY - (ascent - descent) / 2
            )
            let textImage = renderedTextImage(
                text: statusText,
                fontAttributes: statusAttributes,
                width: max(1, CGFloat(statusWidth)),
                height: max(1, ascent + descent)
            )
            if let textImage, let gradient = gradientStatusImage(width: textImage.width, height: textImage.height) {
                // 文字灰度图（黑底白字）即蒙版：白处显示渐变，黑处透明。
                if let masked = gradient.masking(textImage) {
                    context.draw(masked, in: CGRect(
                        x: origin.x,
                        y: origin.y,
                        width: CGFloat(textImage.width),
                        height: CGFloat(textImage.height)
                    ))
                } else {
                    // 蒙版合成失败退回单色白——状态行丢了颜色但不该整行消失。
                    context.textPosition = origin
                    CTLineDraw(statusLine, context)
                }
            } else {
                context.textPosition = origin
                CTLineDraw(statusLine, context)
            }
        }

        // 5) 防伪二维码：贴在水印块的另一侧角上。
        //    画不上就跳过——取证图的主体是照片，二维码是增强项，不能反过来吃掉主流程。
        if hasQR,
           let code = QRCodeRenderer.makeImage(payload: trimmedQR),
           code.width > 0, code.height > 0 {
            let frame = QRCodeRenderer.frame(
                inCanvasOf: CGSize(width: width, height: height),
                watermarkPosition: layout.position,
                inset: inset
            )
            // 白底：二维码是深色模块，压在暗照片上会读不出来。
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(frame)
            // 最近邻放大，保住模块边缘的锐利度。
            context.interpolationQuality = .none
            context.draw(code, in: frame)
        }

        // 6) 定位小地图：贴在二维码左侧（同属「位置」证据，视觉成组）。
        //    没有瓦片（离线/未开启）或小画幅放不下时跳过——与二维码同一降级纪律。
        if let mapTile, mapTile.width > 0, mapTile.height > 0,
           let mapFrame = QRCodeRenderer.miniMapFrame(
                inCanvasOf: CGSize(width: width, height: height),
                watermarkPosition: layout.position,
                inset: inset
           ) {
            let radius = min(WatermarkLayout.cornerRadius, mapFrame.width / 2)
            context.saveGState()
            context.addPath(CGPath(
                roundedRect: mapFrame,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            ))
            context.clip()
            context.interpolationQuality = .high
            // cover 模式：等比放大到盖住目标框，居中裁掉多余。
            let scale = max(
                mapFrame.width / CGFloat(mapTile.width),
                mapFrame.height / CGFloat(mapTile.height)
            )
            let drawWidth = CGFloat(mapTile.width) * scale
            let drawHeight = CGFloat(mapTile.height) * scale
            context.draw(mapTile, in: CGRect(
                x: mapFrame.midX - drawWidth / 2,
                y: mapFrame.midY - drawHeight / 2,
                width: drawWidth,
                height: drawHeight
            ))
            context.restoreGState()
            // 细白边勾出边界：瓦片底图多浅色，直接贴在亮照片上会融掉。
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
            context.setLineWidth(max(1, width * 0.002))
            context.addPath(CGPath(
                roundedRect: mapFrame,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            ))
            context.strokePath()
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

    /// 系统加粗字体（状态大字用）。取不到 bold 变体时退回常规体。
    private static func makeBoldFont(size: CGFloat) -> CTFont {
        let base = makeFont(size: size)
        var traits = CTFontSymbolicTraits()
        if CTFontGetSymbolicTraits(base).contains(.traitBold) {
            return base
        }
        if let bold = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) {
            traits = CTFontGetSymbolicTraits(bold)
            if traits.contains(.traitBold) {
                return bold
            }
        }
        return base
    }

    /// 把一行 CoreText 文本离屏渲染成黑底白字的灰度图（用作渐变蒙版）。
    private static func renderedTextImage(
        text: String,
        fontAttributes: [NSAttributedString.Key: Any],
        width: CGFloat,
        height: CGFloat
    ) -> CGImage? {
        let pixelWidth = max(1, Int(width.rounded(.up)))
        let pixelHeight = max(1, Int(height.rounded(.up)))
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        // 蒙版语义：白 = 显示。黑底上画白字。
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.textPosition = CGPoint(x: 0, y: 0)
        let whiteAttributes = fontAttributes.merging(
            [NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]
        ) { _, new in new }
        let whiteLine = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: whiteAttributes)
        )
        CTLineDraw(whiteLine, context)
        return context.makeImage()
    }

    /// 横向三停渐变图（#FFD60A → #FF9F0A → #FF6B00），与设计稿「施工中」大字一致。
    private static func gradientStatusImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let colors = [
            CGColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 1),      // #FFD60A
            CGColor(srgbRed: 1, green: 0.624, blue: 0.039, alpha: 1),      // #FF9F0A
            CGColor(srgbRed: 1, green: 0.42, blue: 0, alpha: 1),           // #FF6B00
        ] as CFArray
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: [0, 0.45, 1]
        ) else { return nil }
        context.drawLinearGradient(
            gradient,
            start: .zero,
            end: CGPoint(x: width, y: 0),
            options: []
        )
        return context.makeImage()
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
