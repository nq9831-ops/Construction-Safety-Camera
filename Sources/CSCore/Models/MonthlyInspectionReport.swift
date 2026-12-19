import Foundation
import SwiftData

/// 月度检查报告记录（853号令第19条，批次C余项）：每月全面检查的报告落档单据。
///
/// PDF 本身走和照片同一套机制：加密落 `FileStore`（相对路径形如
/// `Reports/monthly/<id>.enc`），`FileAsset(kind: .original)` 挂一行——这样
/// 「纳入备份」不需要改 `LibrarySerializer` 的收集逻辑，备份路径的并集规则
/// （全部 `FileAsset.relPath` ∪ 非空 `Photo.originalPath`/`watermarkedPath`）
/// 本来就覆盖了它。
///
/// 法定要求落到字段上：
/// - 「报告经主要负责人签字」→ `signerName` + `signedAt`（姓名 + 时间戳确认，不做手写签名）；
/// - 「如实记录、不得篡改」→ `contentHash`，对签字后最终版 PDF 明文算 SHA-256，
///   与证据链同款哈希口径（`BackupHashing.sha256Hex`），落库后不应再改；
/// - 「保存不少于3年」→ 本类型不实现删除接口，留存提示在 App 层（备份健康度同款套路）。
@Model
public final class MonthlyInspectionReport {
    @Attribute(.unique) public var id: String

    /// 所属工程（索引语义，与 `Capture.projectId` 同款——工程改名/迁移不影响已生成的报告）。
    public var projectId: String?

    /// 报告覆盖的检查月份起止（自然月，起点 00:00:00，止点月末 23:59:59）。
    public var periodStart: Date
    public var periodEnd: Date
    public var generatedAt: Date

    /// 签字人姓名。`nil` = 尚未签字。
    public var signerName: String?
    /// 签字时间戳。`nil` = 尚未签字。
    public var signedAt: Date?

    /// PDF 密文的库内相对路径（`FileStore` 根下，形如 `Reports/monthly/<id>.enc`）。
    /// 生成后即落盘；签字会在同一份 PDF 上补一页签字信息后重新落盘替换同一路径。
    public var pdfRelPath: String

    /// 签字后最终版 PDF 明文的 SHA-256（小写 hex）。`nil` = 尚未签字固化。
    public var contentHash: String?

    /// 是否已签字（姓名、时间戳、内容哈希三者齐备）。
    public var isSigned: Bool {
        signerName != nil && signedAt != nil && contentHash != nil
    }

    public init(
        id: String = UUID().uuidString,
        projectId: String? = nil,
        periodStart: Date,
        periodEnd: Date,
        generatedAt: Date = .now,
        signerName: String? = nil,
        signedAt: Date? = nil,
        pdfRelPath: String,
        contentHash: String? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.generatedAt = generatedAt
        self.signerName = signerName
        self.signedAt = signedAt
        self.pdfRelPath = pdfRelPath
        self.contentHash = contentHash
    }
}
