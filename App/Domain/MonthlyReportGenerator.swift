import CSCore
import SwiftData
import Foundation

/// 月检报告生成与签字流程（853号令第19条，批次C余项）。
///
/// 职责单一：聚合某工程某自然月的台账数据 → `MonthlyReportBuilder` 画 PDF → 加密落盘 →
/// `MonthlyInspectionReport` 台账记录 + `FileAsset(kind: .original)` 挂一行（纳入备份，见该
/// 模型文件头注释）。不碰 UI，供 `AppEnvironment` 转发、`MonthlyReportSheet` 调用。
struct MonthlyReportGenerator {

    enum GeneratorError: Error {
        /// PDF 绘制返回空数据（`MonthlyReportBuilder.build` 内部失败，理论上不应发生）。
        case renderFailed
        /// 已签字的报告禁止重新生成——内容如实、不得篡改是硬要求，UI 也应提前禁用入口。
        case alreadySigned
    }

    /// 生成（或重新生成）某工程某自然月的报告，产出未签字预览版。
    /// 同工程同周期已有未签字报告时整条覆盖重建；已签字的拒绝重建。
    @discardableResult
    func generate(
        projectId: String?,
        projectName: String,
        periodStart: Date,
        periodEnd: Date,
        in context: ModelContext,
        store: FileStore,
        crypto: FileCrypto,
        calendar: Calendar = .current
    ) throws -> MonthlyInspectionReport {
        let existing = ((try? context.fetch(FetchDescriptor<MonthlyInspectionReport>())) ?? [])
            .first { $0.projectId == projectId && calendar.isDate($0.periodStart, inSameDayAs: periodStart) }
        if let existing, existing.isSigned {
            throw GeneratorError.alreadySigned
        }

        let info = reportInfo(
            projectId: projectId, projectName: projectName,
            periodStart: periodStart, periodEnd: periodEnd,
            signature: nil, in: context
        )
        let pdfData = MonthlyReportBuilder().build(info)
        guard !pdfData.isEmpty else { throw GeneratorError.renderFailed }
        let encrypted = try crypto.encrypt(pdfData)

        let report: MonthlyInspectionReport
        let relPath: String
        if let existing {
            report = existing
            relPath = existing.pdfRelPath
            report.generatedAt = .now
        } else {
            let id = UUID().uuidString
            relPath = "Reports/monthly/\(id).enc"
            report = MonthlyInspectionReport(
                id: id, projectId: projectId,
                periodStart: periodStart, periodEnd: periodEnd,
                pdfRelPath: relPath
            )
            context.insert(report)
        }

        try store.write(encrypted, to: relPath)

        if let asset = ((try? context.fetch(FetchDescriptor<FileAsset>())) ?? [])
            .first(where: { $0.relPath == relPath }) {
            asset.byteSize = encrypted.count
        } else {
            let asset = FileAsset(kind: .original, relPath: relPath, isEncrypted: true, byteSize: encrypted.count)
            context.insert(asset)
        }
        return report
    }

    /// 签字固化：姓名 + 时间戳确认（不做手写签名），重绘出带签字页的最终版并覆盖落盘，
    /// 同一份 PDF 的最终版明文算 `contentHash`——此后 `report.isSigned` 为真，`generate` 拒绝重建。
    func sign(
        _ report: MonthlyInspectionReport,
        signerName: String,
        projectName: String,
        in context: ModelContext,
        store: FileStore,
        crypto: FileCrypto
    ) throws {
        guard !report.isSigned else { return }
        let trimmed = signerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let signedAt = Date.now
        let info = reportInfo(
            projectId: report.projectId, projectName: projectName,
            periodStart: report.periodStart, periodEnd: report.periodEnd,
            signature: (name: trimmed, signedAt: signedAt), in: context
        )
        let pdfData = MonthlyReportBuilder().build(info)
        guard !pdfData.isEmpty else { throw GeneratorError.renderFailed }
        let hash = BackupHashing.sha256Hex(of: pdfData)
        let encrypted = try crypto.encrypt(pdfData)
        try store.write(encrypted, to: report.pdfRelPath)

        report.signerName = trimmed
        report.signedAt = signedAt
        report.contentHash = hash

        if let asset = ((try? context.fetch(FetchDescriptor<FileAsset>())) ?? [])
            .first(where: { $0.relPath == report.pdfRelPath }) {
            asset.byteSize = encrypted.count
        }
    }

    /// 解密读出当前落盘的 PDF 明文，供分享/预览。
    func pdfData(for report: MonthlyInspectionReport, store: FileStore, crypto: FileCrypto) -> Data? {
        guard let cipher = try? store.read(relPath: report.pdfRelPath) else { return nil }
        return try? crypto.decrypt(cipher)
    }

    // MARK: - 数据聚合

    /// 周期内（按 `capturedAt`/`createdAt` 落在 `[periodStart, periodEnd]`）的台账数据聚合成报告要点。
    private func reportInfo(
        projectId: String?,
        projectName: String,
        periodStart: Date,
        periodEnd: Date,
        signature: (name: String, signedAt: Date)?,
        in context: ModelContext
    ) -> MonthlyReportBuilder.ReportInfo {
        let captures = ((try? context.fetch(FetchDescriptor<Capture>(
            predicate: #Predicate { $0.deletedAt == nil }
        ))) ?? []).filter {
            $0.capturedAt >= periodStart && $0.capturedAt <= periodEnd
                && (projectId == nil || $0.projectId == projectId)
        }
        let hazards = ((try? context.fetch(FetchDescriptor<Hazard>())) ?? []).filter {
            $0.createdAt >= periodStart && $0.createdAt <= periodEnd
                && (projectId == nil || $0.projectId == projectId)
        }

        let categoryRows = (try? context.fetch(
            FetchDescriptor<CSCore.Category>(sortBy: [SortDescriptor(\.sortOrder)])
        )) ?? []
        let grouped = Dictionary(grouping: captures, by: \.categoryId)
        let categoryCounts: [(categoryName: String, count: Int)] = CategoryDisplay.entries(from: categoryRows)
            .map { entry in (categoryName: entry.name, count: grouped[entry.id]?.count ?? 0) }
            .filter { $0.count > 0 }

        return MonthlyReportBuilder.ReportInfo(
            projectName: projectName,
            periodStart: periodStart,
            periodEnd: periodEnd,
            generatedAt: .now,
            categoryCounts: categoryCounts,
            totalCaptureCount: captures.count,
            hazardCount: hazards.count,
            majorHazardCount: hazards.filter(\.wasEverMajor).count,
            signature: signature
        )
    }
}
