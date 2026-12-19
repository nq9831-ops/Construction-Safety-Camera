import CSCore
import CoreGraphics
import Foundation

// MARK: - 周报 PDF

/// 《安全工作周报》A4 版式：
///
///     第 1 页（封面/统计）
///       企业抬头（可配置占位字段）
///       《安全工作周报》+ 区间
///       统计卡：总记录数 / 隐患数 / 覆盖栏目数
///       九栏目分布表（含零记录栏目）
///     第 2 页起（明细）
///       隐患记录表：时间 | 检查项 | 工程 | 地点 | 备注（表头每页重复）
///
/// 页数在排版前精确算出（页脚需要），行高固定截断式——报表是给人核对用的，
/// 单行截断比换行错位更不容易看串行。
enum WeeklyReportPDF {

    /// 抬头占位字段（界面可配置，空值落「＿＿」占位线，交付前人工补齐）。
    struct HeaderInfo {
        var companyName: String
        var projectName: String
        var editor: String
        var reviewer: String

        static let `default` = HeaderInfo(companyName: "", projectName: "", editor: "", reviewer: "")
    }

    // 版面常数
    private static let margin = PDFCanvas.margin
    private static let contentWidth = PDFCanvas.a4.width - margin * 2
    /// 明细表行高（单行截断）。
    private static let rowHeight: CGFloat = 18
    /// 明细表列宽（占比，总和 1）：时间 / 检查项 / 工程 / 地点 / 备注。
    private static let baseHazardColumns: [(title: String, ratio: CGFloat)] = [
        ("时间", 0.17), ("检查项", 0.24), ("工程", 0.20), ("地点", 0.17), ("备注", 0.22),
    ]
    /// 带「分包商」列的六列版：责任单位要给足辨识宽度，其余列按比例让。
    private static let subcontractorHazardColumns: [(title: String, ratio: CGFloat)] = [
        ("时间", 0.15), ("检查项", 0.19), ("分包商", 0.14), ("工程", 0.17), ("地点", 0.14), ("备注", 0.21),
    ]

    /// 「有则显」：隐患明细里有分包商数据才挂该列。
    private static func hazardColumns(hasSubcontractor: Bool) -> [(title: String, ratio: CGFloat)] {
        hasSubcontractor ? subcontractorHazardColumns : baseHazardColumns
    }
    /// 隐患明细表标题块占用高度（标题 + 表头 + 间距）。
    private static let hazardHeaderHeight: CGFloat = 66

    /// 生成 PDF 字节。区间内无记录也输出完整报表（统计为零、明细为空表）。
    static func build(
        stats: WeeklyReportBuilder.WeeklyStats,
        header: HeaderInfo,
        packageName: String
    ) -> Data {
        // 页数预计算：1 页统计 + 明细页数。
        let perPage = rowsPerPage()
        let detailPages = max(1, Int(ceil(Double(stats.hazardRows.count) / Double(perPage))))
        let totalPages = 1 + detailPages
        let hazardColumns = Self.hazardColumns(hasSubcontractor: stats.hasSubcontractorData)

        guard let canvas = PDFCanvas.open(totalPages: totalPages) else { return Data() }

        // ---- 第 1 页：统计 ----
        canvas.beginPage()
        var top = PDFCanvas.a4.height - margin

        canvas.drawText(header.companyName.isEmpty ? "＿＿＿＿＿＿＿＿（企业名称）" : header.companyName,
                        top: top - 20, fontSize: 14, bold: true)
        top -= 34
        canvas.drawText("安全工作周报", top: top - 34, fontSize: 26, bold: true)
        top -= 48

        let formatter = MSFormat.dayStyle
        canvas.drawText(
            "统计区间：\(formatter.format(stats.interval.start)) — \(formatter.format(stats.interval.end))",
            top: top - 16, fontSize: 12
        )
        top -= 22
        canvas.drawText("数据来源：\(packageName.isEmpty ? "本地备份包" : packageName)", top: top - 14, fontSize: 10, color: CGColor(gray: 0.45, alpha: 1))
        top -= 26

        // 统计卡（三枚）
        top = drawStatCards(canvas, stats: stats, top: top)
        top -= 10

        // 九栏目分布表
        canvas.drawText("九栏目分布", top: top - 14, fontSize: 13, bold: true)
        top -= 26
        let maxCount = max(1, stats.categoryCounts.map(\.count).max() ?? 1)
        for category in stats.categoryCounts {
            let name = MSCategory.name(for: category.categoryID)
            let barRatio = CGFloat(category.count) / CGFloat(maxCount)
            let nameWidth: CGFloat = 84
            let countWidth: CGFloat = 56
            let barRect = CGRect(
                x: margin + nameWidth,
                y: top - 13,
                width: contentWidth - nameWidth - countWidth,
                height: 11
            )
            // 轨道底
            canvas.fillRect(barRect, color: CGColor(gray: 0.9, alpha: 1))
            // 数量条
            if category.count > 0 {
                canvas.fillRect(
                    CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * barRatio, height: barRect.height),
                    color: MSCategory.isHazard(category.categoryID)
                        ? CGColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.75)
                        : CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.6)
                )
            }
            canvas.drawText(name, top: top - 12, width: nameWidth, fontSize: 11)
            canvas.drawText(
                "\(category.count)",
                x: margin + contentWidth - countWidth, top: top - 12,
                width: countWidth, fontSize: 11
            )
            top -= 19
        }

        // 抬头剩余字段（编制/审核）落在统计页底部
        top -= 8
        canvas.drawHorizontalRule(top: top)
        top -= 20
        let editor = header.editor.isEmpty ? "＿＿＿＿" : header.editor
        let reviewer = header.reviewer.isEmpty ? "＿＿＿＿" : header.reviewer
        canvas.drawText("编制人：\(editor)", top: top - 12, width: contentWidth / 2, fontSize: 11)
        canvas.drawText("审核人：\(reviewer)", x: margin + contentWidth / 2, top: top - 12, width: contentWidth / 2, fontSize: 11)
        top -= 22
        let projectLine = header.projectName.isEmpty ? "＿＿＿＿＿＿（项目名称）" : header.projectName
        canvas.drawText("项目名称：\(projectLine)", top: top - 12, fontSize: 11)

        canvas.drawFooter(pageNumber: 1, note: "施工相机·安全员 · 报告工厂")
        canvas.endPage()

        // ---- 第 2 页起：隐患明细 ----
        var rowIndex = 0
        for page in 0..<detailPages {
            canvas.beginPage()
            var detailTop = PDFCanvas.a4.height - margin
            canvas.drawText(
                "隐患记录明细（共 \(stats.hazardRows.count) 条）",
                top: detailTop - 24, fontSize: 16, bold: true
            )
            detailTop -= 40
            drawHazardTableHead(canvas, top: detailTop, columns: hazardColumns)
            detailTop -= 20

            let rowsOnPage = min(perPage, max(0, stats.hazardRows.count - rowIndex))
            for _ in 0..<rowsOnPage {
                let row = stats.hazardRows[rowIndex]
                drawHazardRow(canvas, row: row, top: detailTop, zebra: rowIndex % 2 == 1, columns: hazardColumns)
                detailTop -= rowHeight
                rowIndex += 1
            }
            canvas.drawFooter(pageNumber: page + 2, note: "施工相机·安全员 · 报告工厂")
            canvas.endPage()
        }

        return canvas.close()
    }

    // MARK: 统计卡

    /// 三枚统计卡：总记录数 / 隐患数 / 覆盖栏目数。返回新的排版光标。
    private static func drawStatCards(
        _ canvas: PDFCanvas,
        stats: WeeklyReportBuilder.WeeklyStats,
        top: CGFloat
    ) -> CGFloat {
        let gap: CGFloat = 12
        let cardWidth = (contentWidth - gap * 2) / 3
        let cardHeight: CGFloat = 64
        let cards: [(String, String, CGColor)] = [
            ("总记录数", "\(stats.totalRecords)", CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.14)),
            ("隐患记录", "\(stats.hazardCount)", CGColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.14)),
            ("覆盖栏目", "\(stats.coveredCategories) / 9", CGColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 0.14)),
        ]
        for (index, card) in cards.enumerated() {
            let rect = CGRect(
                x: margin + CGFloat(index) * (cardWidth + gap),
                y: top - cardHeight,
                width: cardWidth,
                height: cardHeight
            )
            canvas.fillRect(rect, color: card.2)
            canvas.drawText(card.1, x: rect.minX + 14, top: rect.maxY - 30, width: cardWidth - 28, fontSize: 22, bold: true)
            canvas.drawText(card.0, x: rect.minX + 14, top: rect.maxY - 52, width: cardWidth - 28, fontSize: 11, color: CGColor(gray: 0.4, alpha: 1))
        }
        return top - cardHeight
    }

    // MARK: 明细表

    /// 每页明细行数：内容区高度减去标题/表头/页脚余量，再除行高。
    private static func rowsPerPage() -> Int {
        let usable = PDFCanvas.a4.height - margin * 2 - hazardHeaderHeight - 30
        return max(4, Int(usable / rowHeight))
    }

    private static func drawHazardTableHead(_ canvas: PDFCanvas, top: CGFloat, columns: [(title: String, ratio: CGFloat)]) {
        var x = margin
        for column in columns {
            let width = contentWidth * column.ratio
            canvas.drawText(column.title, x: x, top: top - 12, width: width - 8, fontSize: 11, bold: true)
            x += width
        }
        canvas.drawHorizontalRule(top: top - 2, color: CGColor(gray: 0.3, alpha: 1))
    }

    private static func drawHazardRow(
        _ canvas: PDFCanvas,
        row: WeeklyReportBuilder.WeeklyStats.HazardRow,
        top: CGFloat,
        zebra: Bool,
        columns: [(title: String, ratio: CGFloat)]
    ) {
        if zebra {
            canvas.fillRect(
                CGRect(x: margin, y: top - rowHeight, width: contentWidth, height: rowHeight),
                color: CGColor(gray: 0.95, alpha: 1)
            )
        }
        let values: [String] = [
            MSFormat.minute(row.capturedAt),
            row.itemName.isEmpty ? "未填写" : row.itemName,
            row.subcontractorName ?? "—",
            row.projectName,
            row.siteName,
            row.note?.isEmpty == false ? row.note! : "—",
        ]
        var x = margin
        for (index, column) in columns.enumerated() {
            let width = contentWidth * column.ratio
            canvas.drawText(
                values[index],
                x: x, top: top - 13, width: width - 8,
                fontSize: 10
            )
            x += width
        }
        canvas.drawHorizontalRule(top: top - rowHeight, color: CGColor(gray: 0.85, alpha: 1))
    }
}
