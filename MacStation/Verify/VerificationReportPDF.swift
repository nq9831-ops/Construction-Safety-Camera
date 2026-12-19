import CSCore
import CoreGraphics
import Foundation

// MARK: - 校验报告 PDF

/// 单份文件的验真结论，落成一页 A4《校验报告》。
///
/// 版面与 CSCore `PDFReportBuilder` 同源（同字体解析、同页脚、同灰度），
/// 通过 `PDFCanvas` 的绘制原子实现：
///
///     校验报告                       ← 大标题 + 分隔线
///     文件名 / 大小 / 校验时刻        ← 事实栏
///     ─ 结论块（绿/橙/红）─           ← 一句话结论 + 解释
///     文件哈希 / 二维码载荷           ← 证据（等宽小字）
///     命中记录详情（时间/栏目/检查项…） ← 有记录才出现
///     页脚
enum VerificationReportPDF {

    /// 生成 PDF 字节。空证据也输出完整一页（结论如实写「无证据」）。
    static func build(_ result: VerificationEngine.VerificationResult, packageName: String) -> Data {
        // 页数可预知：结论块长度不溢出（文件名/结论文案都有上限），单页足够。
        guard let canvas = PDFCanvas.open(totalPages: 1) else { return Data() }

        canvas.beginPage()
        var top = PDFCanvas.a4.height - PDFCanvas.margin

        // 标题
        canvas.drawText("校验报告", top: top - 30, fontSize: 26, bold: true)
        top -= 44
        canvas.drawHorizontalRule(top: top)
        top -= 24

        // 事实栏
        let facts: [(String, String)] = [
            ("文件名", result.fileName),
            ("文件大小", MSFormat.byteCount(result.fileSize)),
            ("校验时刻", MSFormat.time(result.checkedAt)),
            ("比对库", packageName.isEmpty ? "（未命名备份包）" : packageName),
        ]
        for (title, value) in facts {
            canvas.drawText(title, top: top - 14, width: 90, fontSize: 11, color: CGColor(gray: 0.45, alpha: 1))
            canvas.drawText(value, x: PDFCanvas.margin + 90, top: top - 14, width: PDFCanvas.a4.width - PDFCanvas.margin * 2 - 90, fontSize: 11)
            top -= 20
        }
        top -= 10

        // 结论块（底色随结论变化）
        let (title, detail, tone) = conclusion(of: result.outcome)
        let detailHeight = canvas.estimateHeight(detail, fontSize: 12, width: PDFCanvas.a4.width - PDFCanvas.margin * 2 - 36, lineSpacing: 2) + 24
        let blockRect = CGRect(
            x: PDFCanvas.margin, y: top - detailHeight,
            width: PDFCanvas.a4.width - PDFCanvas.margin * 2, height: detailHeight
        )
        canvas.fillRect(blockRect, color: tone)
        canvas.drawText(
            title,
            x: PDFCanvas.margin + 18, top: blockRect.maxY - 24,
            width: blockRect.width - 36, fontSize: 15, bold: true
        )
        canvas.drawText(
            detail,
            x: PDFCanvas.margin + 18, top: blockRect.maxY - 48,
            width: blockRect.width - 36, fontSize: 12, lineSpacing: 2
        )
        top = blockRect.minY - 20

        // 证据：哈希（等宽 9pt，中点截断由文本框自己截）
        canvas.drawText("文件 SHA-256", top: top - 12, fontSize: 11, bold: true)
        top -= 16
        canvas.drawText(result.fileHash, top: top - 12, fontSize: 9)
        top -= 26

        if case .matchedRecord(let record) = result.outcome {
            canvas.drawText("记录详情", top: top - 12, fontSize: 11, bold: true)
            top -= 16
            let lines: [(String, String)] = [
                ("时间", MSFormat.time(record.capturedAt)),
                ("栏目", MSCategory.name(for: record.categoryID)),
                ("检查项", record.itemName.isEmpty ? "未填写" : record.itemName),
                ("工程", record.projectName),
                ("地点", record.siteName),
                ("备注", record.note?.isEmpty == false ? record.note! : "—"),
                ("原图哈希", record.originalHash),
            ]
            for (title, value) in lines {
                canvas.drawText(title, top: top - 12, width: 80, fontSize: 10, color: CGColor(gray: 0.45, alpha: 1))
                canvas.drawText(
                    value,
                    x: PDFCanvas.margin + 80, top: top - 12,
                    width: PDFCanvas.a4.width - PDFCanvas.margin * 2 - 80,
                    fontSize: 10
                )
                top -= 18
            }
        } else if case .derivedWatermark(let record, let qrPayload) = result.outcome {
            canvas.drawText("防伪码指向的记录", top: top - 12, fontSize: 11, bold: true)
            top -= 16
            let lines: [(String, String)] = [
                ("时间", MSFormat.time(record.capturedAt)),
                ("栏目", MSCategory.name(for: record.categoryID)),
                ("检查项", record.itemName.isEmpty ? "未填写" : record.itemName),
                ("工程", record.projectName),
                ("地点", record.siteName),
                ("二维码载荷", qrPayload),
            ]
            for (title, value) in lines {
                canvas.drawText(title, top: top - 12, width: 80, fontSize: 10, color: CGColor(gray: 0.45, alpha: 1))
                canvas.drawText(
                    value,
                    x: PDFCanvas.margin + 80, top: top - 12,
                    width: PDFCanvas.a4.width - PDFCanvas.margin * 2 - 80,
                    fontSize: 10
                )
                top -= 18
            }
        } else if case .selfConsistent(let qrPayload) = result.outcome {
            canvas.drawText("二维码载荷", top: top - 12, fontSize: 11, bold: true)
            top -= 16
            canvas.drawText(qrPayload, top: top - 12, fontSize: 9)
        } else if case .tamperSuspected(let qrPayload) = result.outcome {
            canvas.drawText("二维码载荷", top: top - 12, fontSize: 11, bold: true)
            top -= 16
            canvas.drawText(qrPayload, top: top - 12, fontSize: 9)
            top -= 20
            canvas.drawText("与文件哈希不一致——若这是本 App 出片的原图，说明字节在拍摄之后被改动。", top: top - 12, fontSize: 10, color: CGColor(gray: 0.35, alpha: 1))
        } else if case .noEvidence(let detail) = result.outcome {
            canvas.drawText("证据说明", top: top - 12, fontSize: 11, bold: true)
            top -= 16
            canvas.drawText(detail, top: top - 12, fontSize: 10, lineSpacing: 2)
        }

        canvas.drawFooter(pageNumber: 1, note: "施工相机·安全员 · 管理台验真")
        canvas.endPage()
        return canvas.close()
    }

    /// 结论的三要素：一句话标题、解释文案、色块底色（浅色）。
    private static func conclusion(
        of outcome: VerificationEngine.Outcome
    ) -> (title: String, detail: String, tone: CGColor) {
        func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor {
            CGColor(red: r, green: g, blue: b, alpha: a)
        }
        switch outcome {
        case .matchedRecord:
            return (
                "校验通过：文件与库中记录逐位一致",
                "拖入文件的 SHA-256 与库中该条记录拍摄瞬间记录的原图哈希完全一致——文件字节未发生任何改动。",
                rgba(0.19, 0.82, 0.35, 0.14)
            )
        case .derivedWatermark:
            return (
                "校验通过：文件为水印图/衍生图，防伪码有效",
                "文件字节哈希与其内嵌防伪码不一致是预期的（水印图烧录后字节必然不同）；防伪码指向的记录在本库中存在，原图字节链路完整。",
                rgba(0.19, 0.82, 0.35, 0.14)
            )
        case .selfConsistent:
            return (
                "文件自洽，但未命中当前库",
                "二维码内哈希与文件字节哈希一致：文件未被改动，防伪链路完整；但当前导入的备份包中没有这条记录，可能来自其他设备或尚未导入的备份包。",
                rgba(1.0, 0.62, 0.04, 0.14)
            )
        case .tamperSuspected:
            return (
                "防伪校验未通过",
                "二维码内哈希与文件实际字节哈希不一致：该文件在拍摄之后被改动过（或防伪码被伪造）。",
                rgba(1.0, 0.27, 0.23, 0.14)
            )
        case .noEvidence:
            return (
                "无有效证据",
                "未能从文件中取得可核对的防伪证据，也未命中库中记录。",
                rgba(0.5, 0.5, 0.55, 0.14)
            )
        }
    }
}
