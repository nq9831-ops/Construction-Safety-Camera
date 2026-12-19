import CoreGraphics
import CoreText
import Foundation

// MARK: - PDF 绘制画布

/// 管理台两张 PDF（校验报告 / 安全工作周报）共用的绘制原子。
///
/// 版式约定与 CSCore `PDFReportBuilder` 完全同源（A4 595×842、48pt 页边距、
/// CoreText 排中文、页脚「第 N / M 页」、图片 letterbox）——那份生成器是
/// 「逐条成页」的项目包版式，直接复用会绑死版面；这里抽取同一套绘制原语，
/// 让管理台的版式与之视觉一致（同一字体解析、同一页脚、同一灰度）。
///
/// 用法：`PDFCanvas(context:)` 后，每页严格 `beginPage()` / `endPage()` 成对，
/// 末尾 `close()`。所有坐标以**页面左下角**为原点（PDF 语义），画布内部
/// 提供 `y` 帮助计算排版光标。
struct PDFCanvas {

    /// A4，单位 pt（与 `PDFReportBuilder.pageSize` 一致）。
    static let a4 = CGSize(width: 595, height: 842)
    /// 页边距（与 `PDFReportBuilder` 一致）。
    static let margin: CGFloat = 48
    /// 页脚基线距页面底边。
    static let footerBottom: CGFloat = 20

    /// 内容区宽度。
    var contentWidth: CGFloat { page.width - Self.margin * 2 }

    private let context: CGContext
    private let data: CFMutableData
    private let page: CGSize
    /// 总页数（封面计入），供页脚显示。
    private var totalPages: Int

    private init(context: CGContext, data: CFMutableData, page: CGSize, totalPages: Int) {
        self.context = context
        self.data = data
        self.page = page
        self.totalPages = totalPages
    }

    /// 开一份文档。`totalPages` 是预先算好的总页数（页脚需要）。
    /// PDF 的页脚写进每页字节流，管理台两张报告的页数都可预知，要求调用方必须给出。
    static func open(pageSize: CGSize = Self.a4, totalPages: Int) -> PDFCanvas? {
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: mutableData) else { return nil }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(
            consumer: consumer,
            mediaBox: &mediaBox,
            nil
        ) else { return nil }
        context.textMatrix = .identity
        return PDFCanvas(context: context, data: mutableData, page: pageSize, totalPages: totalPages)
    }

    // MARK: 页面

    /// 开一页。
    func beginPage() {
        context.beginPDFPage(nil)
    }

    /// 结束当前页。
    func endPage() {
        context.endPDFPage()
    }

    /// 结束文档并返回字节。
    func close() -> Data {
        context.closePDF()
        return data as Data
    }

    // MARK: 文字

    /// 排一段文字。`rect` 顶边即首行起点（CoreText 从顶部往下排）。
    /// 超出矩形自动截断（换页由调用方控制）。
    func drawText(
        _ text: String,
        x: CGFloat = Self.margin,
        top: CGFloat,
        width: CGFloat? = nil,
        fontSize: CGFloat,
        bold: Bool = false,
        color: CGColor = CGColor(gray: 0.1, alpha: 1),
        lineSpacing: CGFloat = 0
    ) {
        let rect = CGRect(
            x: x,
            y: top - estimateHeight(text, fontSize: fontSize, width: width ?? contentWidth) - lineSpacing,
            width: width ?? contentWidth,
            height: estimateHeight(text, fontSize: fontSize, width: width ?? contentWidth) + lineSpacing * 2
        )
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }

        let font = Self.resolverFont(size: fontSize, bold: bold)
        // 行距走 CoreText 段落样式（不引 AppKit）。`.lineSpacing` 在 macOS 上
        // 不可用，用最小/最大行距两个口径夹出同样的效果。
        var lineSpacingValue = lineSpacing
        let styleSettings: [CTParagraphStyleSetting] = lineSpacing > 0
            ? [
                CTParagraphStyleSetting(
                    spec: .minimumLineSpacing,
                    valueSize: MemoryLayout<CGFloat>.size,
                    value: &lineSpacingValue
                ),
                CTParagraphStyleSetting(
                    spec: .maximumLineSpacing,
                    valueSize: MemoryLayout<CGFloat>.size,
                    value: &lineSpacingValue
                ),
            ]
            : []
        let ctStyle = CTParagraphStyleCreate(styleSettings, styleSettings.count)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): ctStyle,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }

    /// 估算多行文字高度（排版光标用）：先按平均字宽估行数再乘行高。
    /// CJK 字符宽约等于字号，ASCII 约一半；这个估算用于分配空间，
    /// 精确换行交给 CTFramesetter（截断风险由「宁可多留一行」吸收）。
    func estimateHeight(_ text: String, fontSize: CGFloat, width: CGFloat, lineSpacing: CGFloat = 0) -> CGFloat {
        guard !text.isEmpty else { return fontSize }
        let cjkCount = text.unicodeScalars.filter { $0.value >= 0x2E80 }.count
        let otherCount = text.unicodeScalars.count - cjkCount
        let textWidth = CGFloat(cjkCount) * fontSize + CGFloat(otherCount) * fontSize * 0.55
        let lines = max(1, Int(ceil(textWidth / max(1, width))))
        return CGFloat(lines) * (fontSize * 1.25) + lineSpacing * CGFloat(lines - 1)
    }

    // MARK: 图片

    /// 在矩形内等比绘制图片（letterbox，不拉伸变形）——与 `PDFReportBuilder.drawImage` 同款。
    func drawImage(_ image: CGImage, in rect: CGRect) {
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

    // MARK: 图形

    /// 矩形色块（统计卡底、表格斑马纹）。
    func fillRect(_ rect: CGRect, color: CGColor) {
        context.setFillColor(color)
        context.fill(rect)
    }

    /// 细线（表格行分隔线）。
    func drawLine(from: CGPoint, to: CGPoint, color: CGColor = CGColor(gray: 0.75, alpha: 1), width: CGFloat = 0.5) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.move(to: from)
        context.addLine(to: to)
        context.strokePath()
    }

    /// 页脚：「第 N / M 页」+ 右侧水印语（与 `PDFReportBuilder.footerLabel` 同款格式）。
    func drawFooter(pageNumber: Int, note: String? = nil) {
        drawText(
            "第 \(pageNumber) / \(totalPages) 页",
            top: Self.footerBottom + 10,
            width: contentWidth / 2,
            fontSize: 10
        )
        if let note {
            drawText(
                note,
                x: Self.margin + contentWidth / 2,
                top: Self.footerBottom + 10,
                width: contentWidth / 2,
                fontSize: 9,
                color: CGColor(gray: 0.55, alpha: 1)
            )
        }
    }

    /// 表头线 + 行分隔线批量画法（表格用）。
    func drawHorizontalRule(top: CGFloat, color: CGColor = CGColor(gray: 0.7, alpha: 1)) {
        drawLine(
            from: CGPoint(x: Self.margin, y: top),
            to: CGPoint(x: Self.margin + contentWidth, y: top),
            color: color
        )
    }

    /// 系统 UI 字体带 CJK 字形；取不到时退回 Helvetica（与 `PDFReportBuilder` 同款解析）。
    private static func resolverFont(size: CGFloat, bold: Bool) -> CTFont {
        if let font = CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString) {
            return font
        }
        let name = bold ? "Helvetica-Bold" : "Helvetica"
        return CTFontCreateWithName(name as CFString, size, nil)
    }
}
