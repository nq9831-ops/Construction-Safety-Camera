import CoreGraphics
import CoreText
import Foundation

/// 隐患整改通知单的三联之一。**每联一页，共 3 页**。
///
/// 存根联留存安质部、被检单位联交受检单位签收、复查联复查时带回销号——
/// 联名角标印在每页右上角，三联内容一致、联名不同。
public enum HazardNoticeCounterpart: String, CaseIterable, Sendable {
    /// 存根联（留底）。
    case stub
    /// 被检单位联（签收）。
    case inspected
    /// 复查联（销号）。
    case review

    /// 联名角标文案。
    public var label: String {
        switch self {
        case .stub: "存根联"
        case .inspected: "被检单位联"
        case .review: "复查联"
        }
    }
}

/// 通知单的一单内容。字段与样表一一对应（迭代总案 §2.3）：
/// 编号 / 受检单位 / 检查单位 / 检查日期 / 隐患内容（部位+正文） /
/// 整改建议 / 时限（限于×年×月×日前） / 签发人 / 被检人签字栏。
public struct HazardNoticeInfo: Sendable {

    /// 编号（`HazardNumberGenerator` 产物，如「安字第 261219-01 号」）。
    public var number: String
    /// 受检单位（责任分包商名；未指派时给「未指派」之类的展示文案）。
    public var inspectedUnit: String
    /// 检查单位（子公司抬头/项目部全称 + 部门名，调用方拼好）。
    public var inspectingUnit: String
    /// 检查日期。
    public var inspectionDate: Date
    /// 部位（分部位记载，如「2#楼东侧 12 层临边」）。
    public var location: String?
    /// 隐患内容正文。
    public var content: String
    /// 整改建议。
    public var rectificationAdvice: String?
    /// 整改时限（「限于 ×年×月×日前」）。nil = 本单不限期。
    public var deadline: Date?
    /// 签发人。
    public var issuedBy: String
    /// 企业抬头（子公司抬头、项目部全称，自上而下逐行居中）。可空。
    public var headerLines: [String]
    /// 整改前水印照片。三联同图：每联都要能对上现场。
    public var beforePhoto: CGImage?
    /// 防伪二维码载荷（原图 SHA-256，与水印码同约定）。nil = 不画码。
    public var qrPayload: String?

    public init(
        number: String,
        inspectedUnit: String,
        inspectingUnit: String,
        inspectionDate: Date,
        location: String? = nil,
        content: String,
        rectificationAdvice: String? = nil,
        deadline: Date? = nil,
        issuedBy: String,
        headerLines: [String] = [],
        beforePhoto: CGImage? = nil,
        qrPayload: String? = nil
    ) {
        self.number = number
        self.inspectedUnit = inspectedUnit
        self.inspectingUnit = inspectingUnit
        self.inspectionDate = inspectionDate
        self.location = location
        self.content = content
        self.rectificationAdvice = rectificationAdvice
        self.deadline = deadline
        self.issuedBy = issuedBy
        self.headerLines = headerLines
        self.beforePhoto = beforePhoto
        self.qrPayload = qrPayload
    }
}

/// 隐患整改通知单 PDF 生成器：三联单，每联一页共 3 页。
///
/// 版面固定 A4（595 × 842 pt），与 `PDFReportBuilder` 同页幅；文字用 CoreText
/// 排（系统 UI 字体带 CJK 字形），照片等比置入，二维码用 `QRCodeRenderer`
/// （与水印防伪码同一约定：内容为原图 SHA-256）。
public struct HazardNoticePDFBuilder {

    /// A4，单位 pt。
    public static let pageSize = CGSize(width: 595, height: 842)
    private static let margin: CGFloat = 44
    /// 联名角标字号与距页角的内缩。
    private static let counterpartFontSize: CGFloat = 12
    private static let counterpartInset: CGFloat = 14
    /// 照片区高度与二维码边长。
    private static let photoHeight: CGFloat = 300
    private static let qrSide: CGFloat = 88
    private static let qrGap: CGFloat = 12
    /// 照片带底线（照片框底部）距页底的高度；签字栏（56–92pt 带）在其下。
    private static let photoBandBottom: CGFloat = 100
    /// 签字栏底部内缩。
    private static let signatureBottom: CGFloat = 56
    private static let footerBottom: CGFloat = 22

    public init() {}

    // MARK: - 字段文案（纯函数，测试直接断言）

    /// 通知单标题。
    public static var title: String { "隐患整改通知单" }

    /// 时限行：「限于 2026年12月22日前」。无时限返回空串（整行不画）。
    public static func deadlineLine(for deadline: Date?, calendar: Calendar) -> String {
        guard let deadline else { return "" }
        return "限于 \(dateText(deadline, calendar: calendar))前"
    }

    /// 检查日期：「2026年12月19日」。
    public static func dateText(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(components.year ?? 0)年\(components.month ?? 0)月\(components.day ?? 0)日"
    }

    /// 隐患内容行：部位与正文分号相接（部位在前，正文在后）；缺部位只给正文。
    public static func contentLine(location: String?, content: String) -> String {
        let trimmedLocation = location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedLocation.isEmpty {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(trimmedLocation)｜\(content.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// 「标签：值」行。值空时只给标签加冒号占位——样表字段一个不少。
    public static func fieldLine(label: String, value: String) -> String {
        "\(label)：\(value)"
    }

    // MARK: - 版面几何（公开给测试断言墨迹落位）

    /// 照片区（不含二维码）。默认版面高度（正文不长时的满幅）。
    public static func photoFrame() -> CGRect {
        let contentWidth = pageSize.width - margin * 2
        return CGRect(
            x: margin,
            y: photoBandBottom,
            width: contentWidth - qrSide - qrGap,
            height: photoHeight
        )
    }

    /// 二维码框（照片右侧、与照片底对齐）。
    public static func qrFrame() -> CGRect {
        CGRect(
            x: pageSize.width - margin - qrSide,
            y: photoBandBottom,
            width: qrSide,
            height: qrSide
        )
    }

    /// 联名角标区（页面右上角）。
    public static func counterpartFrame() -> CGRect {
        CGRect(
            x: pageSize.width - margin - 110,
            y: pageSize.height - counterpartInset - 22,
            width: 110,
            height: 22
        )
    }

    // MARK: - 构建

    /// 生成 PDF 字节流。恒为 3 页（三联单），即便部分字段留空。
    public func build(_ info: HazardNoticeInfo, calendar: Calendar = .current) -> Data {
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: mutableData)
        else { return Data() }

        var mediaBox = CGRect(origin: .zero, size: Self.pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }
        context.textMatrix = .identity

        let counterparts = HazardNoticeCounterpart.allCases
        for (offset, counterpart) in counterparts.enumerated() {
            drawPage(
                info,
                counterpart: counterpart,
                pageNumber: offset + 1,
                totalPages: counterparts.count,
                calendar: calendar,
                in: context,
                mediaBox: mediaBox
            )
        }
        context.closePDF()
        return mutableData as Data
    }

    // MARK: - 单联一页

    private func drawPage(
        _ info: HazardNoticeInfo,
        counterpart: HazardNoticeCounterpart,
        pageNumber: Int,
        totalPages: Int,
        calendar: Calendar,
        in context: CGContext,
        mediaBox: CGRect
    ) {
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }

        let contentWidth = mediaBox.width - Self.margin * 2
        var top = mediaBox.height - Self.counterpartInset - 40

        // 联名角标（右上角，红色小字）。
        drawText(
            counterpart.label,
            in: Self.counterpartFrame(),
            fontSize: Self.counterpartFontSize,
            bold: true,
            color: CGColor(red: 0.75, green: 0.1, blue: 0.1, alpha: 1),
            alignment: .right,
            in: context
        )

        // 企业抬头（子公司/项目部全称，逐行居中）。
        for header in info.headerLines where !header.isEmpty {
            drawText(
                header,
                in: CGRect(x: Self.margin, y: top - 18, width: contentWidth, height: 18),
                fontSize: 12,
                bold: false,
                color: Self.inkColor,
                alignment: .center,
                in: context
            )
            top -= 22
        }

        // 标题。
        drawText(
            Self.title,
            in: CGRect(x: Self.margin, y: top - 34, width: contentWidth, height: 34),
            fontSize: 22,
            bold: true,
            color: Self.inkColor,
            alignment: .center,
            in: context
        )
        top -= 44

        // 编号（右对齐）。
        drawText(
            Self.fieldLine(label: "编号", value: info.number),
            in: CGRect(x: Self.margin, y: top - 16, width: contentWidth, height: 16),
            fontSize: 12,
            bold: true,
            color: Self.inkColor,
            alignment: .right,
            in: context
        )
        top -= 24
        drawRule(y: top, width: contentWidth, in: context)
        top -= 14

        // 样表字段。
        let fieldFontSize: CGFloat = 12
        var fieldLines: [(String, CGFloat)] = [
            (Self.fieldLine(label: "受检单位", value: info.inspectedUnit), 18),
            (Self.fieldLine(label: "检查单位", value: info.inspectingUnit), 18),
            (Self.fieldLine(label: "检查日期", value: Self.dateText(info.inspectionDate, calendar: calendar)), 18),
        ]

        // 隐患内容（部位+正文）：整段排版，行数按宽度自适应。
        let contentWidthForWrap = contentWidth - 66
        let contentLine = Self.contentLine(location: info.location, content: info.content)
        let contentHeight = Self.wrappedHeight(
            contentLine,
            fontSize: fieldFontSize,
            width: contentWidthForWrap,
            minimum: 20
        )
        fieldLines.append((Self.fieldLine(label: "隐患内容", value: ""), 0))

        let advice = info.rectificationAdvice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let adviceHeight = advice.isEmpty
            ? 0
            : Self.wrappedHeight(advice, fontSize: fieldFontSize, width: contentWidthForWrap, minimum: 0)
        let deadline = Self.deadlineLine(for: info.deadline, calendar: calendar)

        // 预算文字块总高，给照片与签字栏留足空间。
        var textBlockTop = top
        for (line, height) in fieldLines where !line.isEmpty {
            drawText(
                line,
                in: CGRect(x: Self.margin, y: textBlockTop - 18, width: contentWidth, height: 18),
                fontSize: fieldFontSize,
                bold: false,
                color: Self.inkColor,
                alignment: .left,
                in: context
            )
            textBlockTop -= max(18, height)
        }
        // 隐患内容正文：标签行下缩进排版。
        if !contentLine.isEmpty {
            drawText(
                contentLine,
                in: CGRect(
                    x: Self.margin + 66,
                    y: textBlockTop - contentHeight,
                    width: contentWidthForWrap,
                    height: contentHeight
                ),
                fontSize: fieldFontSize,
                bold: false,
                color: Self.inkColor,
                alignment: .left,
                in: context
            )
            textBlockTop -= contentHeight + 4
        }
        // 整改建议。
        if !advice.isEmpty {
            drawText(
                Self.fieldLine(label: "整改建议", value: ""),
                in: CGRect(x: Self.margin, y: textBlockTop - 18, width: contentWidth, height: 18),
                fontSize: fieldFontSize,
                bold: false,
                color: Self.inkColor,
                alignment: .left,
                in: context
            )
            drawText(
                advice,
                in: CGRect(
                    x: Self.margin + 66,
                    y: textBlockTop - 18 - adviceHeight,
                    width: contentWidthForWrap,
                    height: adviceHeight
                ),
                fontSize: fieldFontSize,
                bold: false,
                color: Self.inkColor,
                alignment: .left,
                in: context
            )
            textBlockTop -= 18 + adviceHeight + 4
        }
        // 整改时限。
        if !deadline.isEmpty {
            drawText(
                Self.fieldLine(label: "整改时限", value: deadline),
                in: CGRect(x: Self.margin, y: textBlockTop - 18, width: contentWidth, height: 18),
                fontSize: fieldFontSize,
                bold: true,
                color: Self.inkColor,
                alignment: .left,
                in: context
            )
            textBlockTop -= 22
        }

        // 照片带：高度随正文余量收缩（长隐患内容不挤压照片、不与签字栏打架）。
        let bandBottom = Self.photoBandBottom
        let bandHeight = max(0, min(Self.photoHeight, textBlockTop - 12 - bandBottom))
        if bandHeight > 0 {
            let photoFrame = CGRect(
                x: Self.margin,
                y: bandBottom,
                width: contentWidth - Self.qrSide - Self.qrGap,
                height: bandHeight
            )
            if let photo = info.beforePhoto {
                drawImage(photo, in: photoFrame, in: context)
            }
            drawRule(y: photoFrame.minY, width: photoFrame.width, x: photoFrame.minX, in: context)
            drawRule(y: photoFrame.maxY, width: photoFrame.width, x: photoFrame.minX, in: context)
            drawRule(x: photoFrame.minX, from: photoFrame.minY, to: photoFrame.maxY, in: context)
            drawRule(x: photoFrame.maxX, from: photoFrame.minY, to: photoFrame.maxY, in: context)

            drawText(
                "整改前现状照片（防伪水印）",
                in: CGRect(x: photoFrame.minX, y: photoFrame.maxY + 2, width: photoFrame.width, height: 14),
                fontSize: 10,
                bold: false,
                color: Self.inkColor,
                alignment: .center,
                in: context
            )

            // 防伪二维码（原图哈希，与水印码同约定），与照片底对齐。
            if let payload = info.qrPayload, !payload.isEmpty,
               let qr = QRCodeRenderer.makeImage(payload: payload, scale: 6) {
                let qrFrame = CGRect(
                    x: mediaBox.width - Self.margin - Self.qrSide,
                    y: bandBottom,
                    width: Self.qrSide,
                    height: Self.qrSide
                )
                context.draw(qr, in: qrFrame)
                drawText(
                    "扫码验真",
                    in: CGRect(x: qrFrame.minX, y: qrFrame.maxY + 2, width: qrFrame.width, height: 14),
                    fontSize: 10,
                    bold: false,
                    color: Self.inkColor,
                    alignment: .center,
                    in: context
                )
            }
        }

        // 签字栏：签发人 + 被检人签字（空白下划线）。
        let signatureY = Self.signatureBottom + 10
        drawText(
            Self.fieldLine(label: "签发人（签字）", value: info.issuedBy),
            in: CGRect(x: Self.margin, y: signatureY, width: contentWidth / 2, height: 16),
            fontSize: 12,
            bold: false,
            color: Self.inkColor,
            alignment: .left,
            in: context
        )
        drawText(
            "被检人（签收）签字：",
            in: CGRect(x: Self.margin, y: signatureY - 24, width: 150, height: 16),
            fontSize: 12,
            bold: false,
            color: Self.inkColor,
            alignment: .left,
            in: context
        )
        // 签字空白线。
        let blankStart = Self.margin + 150
        context.setStrokeColor(Self.inkColor)
        context.setLineWidth(0.8)
        context.move(to: CGPoint(x: blankStart, y: signatureY - 26))
        context.addLine(to: CGPoint(x: Self.margin + contentWidth - 90, y: signatureY - 26))
        context.strokePath()
        drawText(
            "日期：",
            in: CGRect(x: Self.margin + contentWidth - 84, y: signatureY - 24, width: 84, height: 16),
            fontSize: 12,
            bold: false,
            color: Self.inkColor,
            alignment: .left,
            in: context
        )
        context.move(to: CGPoint(x: Self.margin + contentWidth - 48, y: signatureY - 26))
        context.addLine(to: CGPoint(x: Self.margin + contentWidth, y: signatureY - 26))
        context.strokePath()

        // 页脚：页码 + 联名。
        drawText(
            "第 \(pageNumber) / \(totalPages) 页 · \(counterpart.label)",
            in: CGRect(x: Self.margin, y: Self.footerBottom, width: contentWidth, height: 14),
            fontSize: 10,
            bold: false,
            color: Self.inkColor,
            alignment: .center,
            in: context
        )
    }

    // MARK: - 绘制原子

    private static let inkColor = CGColor(gray: 0.1, alpha: 1)

    private func drawRule(
        y: CGFloat,
        width: CGFloat,
        x: CGFloat = HazardNoticePDFBuilder.margin,
        in context: CGContext
    ) {
        context.setStrokeColor(Self.inkColor)
        context.setLineWidth(0.8)
        context.move(to: CGPoint(x: x, y: y))
        context.addLine(to: CGPoint(x: x + width, y: y))
        context.strokePath()
    }

    private func drawRule(
        x: CGFloat,
        from: CGFloat,
        to: CGFloat,
        in context: CGContext
    ) {
        context.setStrokeColor(Self.inkColor)
        context.setLineWidth(0.8)
        context.move(to: CGPoint(x: x, y: from))
        context.addLine(to: CGPoint(x: x, y: to))
        context.strokePath()
    }

    /// 文字对齐（CoreText 原生枚举：CSCore 不依赖 AppKit/UIKit）。
    private enum TextAlignment {
        case left, center, right

        var ctAlignment: CTTextAlignment {
            switch self {
            case .left: .left
            case .center: .center
            case .right: .right
            }
        }
    }

    /// CoreText 排一段文字。矩形顶边即首行起点（PDF 原点在左下）。
    private func drawText(
        _ text: String,
        in rect: CGRect,
        fontSize: CGFloat,
        bold: Bool,
        color: CGColor,
        alignment: TextAlignment,
        in context: CGContext
    ) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }

        let font = resolverFont(size: fontSize, bold: bold)
        var ctAlignment = alignment.ctAlignment
        let paragraphSettings = [
            CTParagraphStyleSetting(
                spec: .alignment,
                valueSize: MemoryLayout<CTTextAlignment>.size,
                value: &ctAlignment
            )
        ]
        let paragraph = CTParagraphStyleCreate(paragraphSettings, paragraphSettings.count)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }

    /// 计算一段文字在给定宽度下排版所需的实际高度（先量后排，避免截断）。
    static func wrappedHeight(_ text: String, fontSize: CGFloat, width: CGFloat, minimum: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return minimum }
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil
        )
        return max(minimum, ceil(size.height))
    }

    private func resolverFont(size: CGFloat, bold: Bool) -> CTFont {
        if let font = CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString) {
            return font
        }
        let name = bold ? "Helvetica-Bold" : "Helvetica"
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    /// 照片等比绘制（letterbox），不拉伸变形。
    private func drawImage(_ image: CGImage, in rect: CGRect, in context: CGContext) {
        guard rect.width > 0, rect.height > 0, image.width > 0, image.height > 0 else { return }

        let imageAspect = CGFloat(image.width) / CGFloat(image.height)
        let boxAspect = rect.width / rect.height

        var target = rect
        if imageAspect > boxAspect {
            target.size.height = rect.width / imageAspect
            target.origin.y = rect.midY - target.size.height / 2
        } else {
            target.size.width = rect.height * imageAspect
            target.origin.x = rect.midX - target.size.width / 2
        }
        context.draw(image, in: target)
    }
}
