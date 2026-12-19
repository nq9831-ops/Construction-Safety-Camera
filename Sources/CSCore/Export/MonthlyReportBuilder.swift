import CoreGraphics
import CoreText
import Foundation

/// 月度检查报告 PDF 生成器（853号令第19条，批次C余项）。
///
/// 版面比隐患通知单三联单自由——853号令只要求「每月至少1次全面检查，
/// 报告经主要负责人签字，留存不少于3年」，没有规定固定联式，所以这里是
/// 一页「概览表」+（签字后）一页「签字信息」，不是逐条拍照页。
///
/// 绘制原语（字体解析、文字排版）与 `PDFReportBuilder` 同款手法，各自独立一份：
/// 两者都是纯 CoreText/CoreGraphics 调用，没有共享状态，分开维护比强行抽公共基类
/// 更不容易在未来改版时相互牵连。
public struct MonthlyReportBuilder {

    /// 报告要点。签字信息（`signature`）为空时生成「未签字版」预览，
    /// 签字后调用方重新传入签字信息再生成一次覆盖落盘——`contentHash` 必须对
    /// 签字后的最终版算，哈希才有「不可篡改」的意义。
    public struct ReportInfo {
        public var projectName: String
        public var periodStart: Date
        public var periodEnd: Date
        public var generatedAt: Date
        /// 本月各栏目的检查记录条数，按栏目展示顺序给入（概览表行）。
        public var categoryCounts: [(categoryName: String, count: Int)]
        public var totalCaptureCount: Int
        public var hazardCount: Int
        public var majorHazardCount: Int
        /// 已签字时填：姓名 + 时间戳确认（853号令要求「签字」，不强制手写笔迹）。
        public var signature: (name: String, signedAt: Date)?

        public init(
            projectName: String,
            periodStart: Date,
            periodEnd: Date,
            generatedAt: Date,
            categoryCounts: [(categoryName: String, count: Int)],
            totalCaptureCount: Int,
            hazardCount: Int,
            majorHazardCount: Int,
            signature: (name: String, signedAt: Date)? = nil
        ) {
            self.projectName = projectName
            self.periodStart = periodStart
            self.periodEnd = periodEnd
            self.generatedAt = generatedAt
            self.categoryCounts = categoryCounts
            self.totalCaptureCount = totalCaptureCount
            self.hazardCount = hazardCount
            self.majorHazardCount = majorHazardCount
            self.signature = signature
        }
    }

    public static let pageSize = CGSize(width: 595, height: 842)
    private static let margin: CGFloat = 48

    public init() {}

    /// 生成 PDF 字节。有签字信息时多出一页签字页；没有时只有概览页（未签字预览）。
    public func build(_ info: ReportInfo) -> Data {
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: mutableData)
        else { return Data() }

        var mediaBox = CGRect(origin: .zero, size: Self.pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }
        context.textMatrix = .identity

        drawOverviewPage(info, in: context, mediaBox: mediaBox)
        if let signature = info.signature {
            drawSignaturePage(info, signature: signature, in: context, mediaBox: mediaBox)
        }
        context.closePDF()
        return mutableData as Data
    }

    // MARK: - 页面

    private func drawOverviewPage(_ info: ReportInfo, in context: CGContext, mediaBox: CGRect) {
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }

        let contentWidth = mediaBox.width - Self.margin * 2
        var top = mediaBox.height - Self.margin - 44

        drawText(
            "\(info.projectName) · 月度安全检查报告",
            in: CGRect(x: Self.margin, y: top - 36, width: contentWidth, height: 36),
            fontSize: 22, bold: true, in: context
        )
        top -= 54

        let lines = [
            "检查周期：\(formattedDate(info.periodStart)) 至 \(formattedDate(info.periodEnd))",
            "报告生成：\(formattedDateTime(info.generatedAt))",
            "本月检查记录数：\(info.totalCaptureCount)",
            "本月隐患数：\(info.hazardCount)（其中重大隐患 \(info.majorHazardCount) 条）",
        ]
        for line in lines {
            drawText(
                line,
                in: CGRect(x: Self.margin, y: top - 20, width: contentWidth, height: 20),
                fontSize: 12, bold: false, in: context
            )
            top -= 26
        }

        top -= 10
        drawText(
            "分栏目检查记录数",
            in: CGRect(x: Self.margin, y: top - 20, width: contentWidth, height: 20),
            fontSize: 14, bold: true, in: context
        )
        top -= 28
        for row in info.categoryCounts {
            drawText(
                "\(row.categoryName)：\(row.count)",
                in: CGRect(x: Self.margin + 8, y: top - 18, width: contentWidth - 8, height: 18),
                fontSize: 11, bold: false, in: context
            )
            top -= 22
        }

        if info.signature == nil {
            top -= 16
            drawText(
                "本报告尚未签字，仅为预览版；签字后将自动生成签字页并重新固化存档。",
                in: CGRect(x: Self.margin, y: top - 32, width: contentWidth, height: 32),
                fontSize: 10, bold: false, in: context
            )
        }
    }

    private func drawSignaturePage(
        _ info: ReportInfo,
        signature: (name: String, signedAt: Date),
        in context: CGContext,
        mediaBox: CGRect
    ) {
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }

        let contentWidth = mediaBox.width - Self.margin * 2
        var top = mediaBox.height - Self.margin - 44

        drawText(
            "签字确认",
            in: CGRect(x: Self.margin, y: top - 32, width: contentWidth, height: 32),
            fontSize: 20, bold: true, in: context
        )
        top -= 48

        let lines = [
            "本报告由主要负责人确认如实、完整，并对本月安全检查结果负责。",
            "签字人：\(signature.name)",
            "签字时间：\(formattedDateTime(signature.signedAt))",
        ]
        for line in lines {
            drawText(
                line,
                in: CGRect(x: Self.margin, y: top - 20, width: contentWidth, height: 20),
                fontSize: 12, bold: false, in: context
            )
            top -= 28
        }

        top -= 10
        drawText(
            "签字方式：输入姓名 + 时间戳确认（非手写签名）。本页固化后，报告内容按签字时刻" +
                "的哈希值存档，与证据链同款口径，不得篡改。",
            in: CGRect(x: Self.margin, y: top - 40, width: contentWidth, height: 40),
            fontSize: 10, bold: false, in: context
        )
    }

    // MARK: - 绘制原语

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

    private func resolverFont(size: CGFloat, bold: Bool) -> CTFont {
        if let font = CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString) {
            return font
        }
        let name = bold ? "Helvetica-Bold" : "Helvetica"
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    private static let dateStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private static let dateTimeStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .autoupdatingCurrent,
        calendar: Calendar(identifier: .gregorian)
    )

    private func formattedDate(_ date: Date) -> String { date.formatted(Self.dateStyle) }
    private func formattedDateTime(_ date: Date) -> String { date.formatted(Self.dateTimeStyle) }
}
