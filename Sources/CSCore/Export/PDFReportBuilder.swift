import CoreGraphics
import CoreText
import Foundation

/// PDF 项目包里的一条记录。
///
/// 图片以 `CGImage` 传入而非某个图片类型，导出层因此不依赖水印/像素管线。
public struct ReportEntry {
    public var title: String
    public var capturedAt: Date
    public var note: String?
    /// 已渲染好的图片（通常是水印图）。为 nil 时该页只排文字。
    public var image: CGImage?
    /// 媒体类型标注，例如「视频 · 00:12」。`nil` 表示普通照片、不额外标注。
    ///
    /// 用字符串而不是枚举：报告是给人看的，这里只需要一行说明；
    /// 引入媒体枚举会把 PDF 层和设备媒体概念绑死。
    public var mediaLabel: String?

    public init(
        title: String,
        capturedAt: Date,
        note: String? = nil,
        image: CGImage? = nil,
        mediaLabel: String? = nil
    ) {
        self.title = title
        self.capturedAt = capturedAt
        self.note = note
        self.image = image
        self.mediaLabel = mediaLabel
    }
}

/// 逐条成页的 PDF 项目包生成器。
///
/// 版面固定 A4（595 × 842 pt）：封面单独一页，之后每条记录一页。
/// 每页严格成对调用 `beginPDFPage()` / `endPDFPage()`，末尾 `closePDF()`。
public struct PDFReportBuilder {

    /// 封面信息。字段均为「拍摄瞬间已确定」的事实，生成时不改写。
    public struct CoverInfo {
        public var projectName: String
        public var dateRange: String
        public var photographer: String
        public var photoCount: Int
        /// 证据链头（批次 E）。nil 时不绘制链信息行，保持旧版式。
        public var chainHead: String?
        /// 存量锚点（批次 E）。nil 时不绘制。
        public var chainAnchor: String?

        public init(
            projectName: String,
            dateRange: String,
            photographer: String,
            photoCount: Int,
            chainHead: String? = nil,
            chainAnchor: String? = nil
        ) {
            self.projectName = projectName
            self.dateRange = dateRange
            self.photographer = photographer
            self.photoCount = photoCount
            self.chainHead = chainHead
            self.chainAnchor = chainAnchor
        }
    }

    /// 封面证据链行的固定文案（供绘制与测试断言共用）。
    public static func coverEvidenceLines(chainHead: String?, chainAnchor: String?) -> [String] {
        var lines: [String] = []
        if let chainHead, !chainHead.isEmpty {
            lines.append("证据链头：\(chainHead)")
        }
        if let chainAnchor, !chainAnchor.isEmpty {
            lines.append("存量锚点：\(chainAnchor)")
        }
        return lines
    }

    /// A4，单位 pt。
    public static let pageSize = CGSize(width: 595, height: 842)
    private static let margin: CGFloat = 48
    /// 页脚文字距页面底边（PDF 原点在左下）的距离与行高。
    private static let footerBottom: CGFloat = 20
    private static let footerHeight: CGFloat = 14

    public init() {}

    /// 生成 PDF 字节流。
    ///
    /// 即便 `entries` 为空也返回一页封面，不会产出 0 页文档。
    public func build(cover: CoverInfo, entries: [ReportEntry]) -> Data {
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: mutableData)
        else { return Data() }

        var mediaBox = CGRect(origin: .zero, size: Self.pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        context.textMatrix = .identity

        // 封面算第 1 页，条目从第 2 页起，总页数固定可先知。
        let totalPages = entries.count + 1
        drawCover(cover, pageNumber: 1, totalPages: totalPages, in: context, mediaBox: mediaBox)
        for (offset, entry) in entries.enumerated() {
            drawEntry(
                entry,
                pageNumber: offset + 2,
                totalPages: totalPages,
                in: context,
                mediaBox: mediaBox
            )
        }
        context.closePDF()

        return mutableData as Data
    }

    // MARK: - 页面

    private func drawCover(
        _ cover: CoverInfo,
        pageNumber: Int,
        totalPages: Int,
        in context: CGContext,
        mediaBox: CGRect
    ) {
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }

        drawFooter(pageNumber: pageNumber, totalPages: totalPages, in: context, mediaBox: mediaBox)

        let contentWidth = mediaBox.width - Self.margin * 2
        var top = mediaBox.height - Self.margin - 60

        drawText(
            cover.projectName,
            in: CGRect(x: Self.margin, y: top - 44, width: contentWidth, height: 44),
            fontSize: 28,
            bold: true,
            in: context
        )
        top -= 80

        let lines = [
            "拍摄区间：\(cover.dateRange)",
            "拍摄人：\(cover.photographer)",
            "照片数：\(cover.photoCount)",
        ]
        for line in lines {
            drawText(
                line,
                in: CGRect(x: Self.margin, y: top - 22, width: contentWidth, height: 22),
                fontSize: 13,
                bold: false,
                in: context
            )
            top -= 30
        }

        // 证据链行：链头与存量锚点固定排在三行基础信息之后，字号略小以保证
        // 64 位 hex 在 A4 内容宽度内单行完整显示；无链信息时不出行、版式不变。
        let evidenceLines = Self.coverEvidenceLines(
            chainHead: cover.chainHead,
            chainAnchor: cover.chainAnchor
        )
        if !evidenceLines.isEmpty {
            top -= 4
            for line in evidenceLines {
                drawText(
                    line,
                    in: CGRect(x: Self.margin, y: top - 16, width: contentWidth, height: 16),
                    fontSize: 9,
                    bold: false,
                    in: context
                )
                top -= 18
            }
        }
    }

    private func drawEntry(
        _ entry: ReportEntry,
        pageNumber: Int,
        totalPages: Int,
        in context: CGContext,
        mediaBox: CGRect
    ) {
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }

        drawFooter(pageNumber: pageNumber, totalPages: totalPages, in: context, mediaBox: mediaBox)

        let contentWidth = mediaBox.width - Self.margin * 2
        var top = mediaBox.height - Self.margin

        drawText(
            entry.title,
            in: CGRect(x: Self.margin, y: top - 32, width: contentWidth, height: 32),
            fontSize: 20,
            bold: true,
            in: context
        )
        top -= 42

        drawText(
            formatted(entry.capturedAt),
            in: CGRect(x: Self.margin, y: top - 16, width: contentWidth, height: 16),
            fontSize: 11,
            bold: false,
            in: context
        )
        top -= 26

        // 媒体标注（视频有时长）。放在时间下方独占一行：
        // 报告读者需要一眼看出这一条是视频、多久，而不是从有没有图上猜。
        if let mediaLabel = entry.mediaLabel, !mediaLabel.isEmpty {
            drawText(
                mediaLabel,
                in: CGRect(x: Self.margin, y: top - 16, width: contentWidth, height: 16),
                fontSize: 11,
                bold: true,
                in: context
            )
            top -= 22
        }

        if let note = entry.note, !note.isEmpty {
            drawText(
                note,
                in: CGRect(x: Self.margin, y: top - 44, width: contentWidth, height: 44),
                fontSize: 11,
                bold: false,
                in: context
            )
            top -= 52
        }

        let imageHeight = top - Self.margin
        if imageHeight > 0, let image = entry.image {
            drawImage(image, in: CGRect(x: Self.margin, y: Self.margin, width: contentWidth, height: imageHeight), in: context)
        }
    }

    // MARK: - 页脚

    /// 页脚文案：`第 N / M 页`。封面计入页码，M 恒为条目数 + 1。
    static func footerLabel(pageNumber: Int, totalPages: Int) -> String {
        "第 \(pageNumber) / \(totalPages) 页"
    }

    /// 在页面底部（正文下边距以下）绘制页码，与正文图文区不重叠。
    private func drawFooter(
        pageNumber: Int,
        totalPages: Int,
        in context: CGContext,
        mediaBox: CGRect
    ) {
        let contentWidth = mediaBox.width - Self.margin * 2
        drawText(
            Self.footerLabel(pageNumber: pageNumber, totalPages: totalPages),
            in: CGRect(
                x: Self.margin,
                y: Self.footerBottom,
                width: contentWidth,
                height: Self.footerHeight
            ),
            fontSize: 10,
            bold: false,
            in: context
        )
    }

    // MARK: - 绘制原子

    /// 用 CoreText 在给定矩形内排一段文字。矩形顶边即首行起点（PDF 原点在左下）。
    private func drawText(
        _ text: String,
        in rect: CGRect,
        fontSize: CGFloat,
        bold: Bool,
        in context: CGContext
    ) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }

        let font = resolverFont(size: fontSize, bold: bold)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }

    /// 系统 UI 字体带 CJK 字形；取不到时退回 Helvetica。
    private func resolverFont(size: CGFloat, bold: Bool) -> CTFont {
        if let font = CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString) {
            return font
        }
        let name = bold ? "Helvetica-Bold" : "Helvetica"
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    /// 在矩形内等比绘制图片（letterbox），不拉伸变形。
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

    /// 报告时间戳固定为 `yyyy-MM-dd HH:mm`，不受系统 locale 影响。
    ///
    /// 用 `Date.VerbatimFormatStyle` 而非 `Date.FormatStyle`：后者字段间的分隔符
    /// 由 locale 决定（en_US_POSIX 下是 `12/14/2025, 09:20`），表达不了这个形状；
    /// Verbatim 逐字段拼装，输出与 `DateFormatter` 的 `yyyy-MM-dd HH:mm` 逐字节相同
    /// （已用探针在同一 Date 上对拍验证）。
    /// `timeZone` 取 `autoupdatingCurrent`，跟随系统时区变化。
    private static let timestampStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private func formatted(_ date: Date) -> String {
        date.formatted(Self.timestampStyle)
    }
}
