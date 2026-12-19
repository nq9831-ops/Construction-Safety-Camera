import Foundation

// MARK: - 备份健康度

/// 备份健康状态。
///
/// 与 853 号令「如实记录、保存 ≥3 年」的存档义务合并叙事：本枚举只描述
/// 「距上次成功备份多久 / 是否失败 / 是否开启」，界面据此给出不打扰的提示条。
public enum BackupHealthStatus: String, Equatable, Sendable, CaseIterable {
    /// 未开启自动备份（开关关闭，或尚未连接备份文件夹 / 设置备份密码）。
    case notEnabled
    /// 最近一次备份失败（或上次备份读取到警告级错误）。
    case failed
    /// 已开启自动备份但从未成功备份过。
    case neverBackedUp
    /// 正常：最近一次成功备份在 1 天内。
    case healthy
    /// 提醒：距上次成功备份 2–6 天。
    case reminder
    /// 警告：距上次成功备份 7–29 天。
    case warning
    /// 已过期：距上次成功备份 ≥ 30 天。
    case expired
}

/// 提示条的视觉/语义级别。CSCore 不依赖 UIKit/SwiftUI，颜色由 App 层映射。
public enum BackupHealthSeverity: Int, Equatable, Sendable, Comparable {
    case normal = 0
    case info = 1
    case warning = 2
    case critical = 3

    public static func < (lhs: BackupHealthSeverity, rhs: BackupHealthSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 健康度评估输入。全部是纯值，测试可注入固定时间。
public struct BackupHealthInput: Equatable, Sendable {
    public var lastSuccessAt: Date?
    public var lastError: String?
    public var autoBackupEnabled: Bool
    public var isConnected: Bool
    public var hasBackupPassword: Bool
    public var now: Date

    public init(
        lastSuccessAt: Date? = nil,
        lastError: String? = nil,
        autoBackupEnabled: Bool,
        isConnected: Bool,
        hasBackupPassword: Bool,
        now: Date
    ) {
        self.lastSuccessAt = lastSuccessAt
        self.lastError = lastError
        self.autoBackupEnabled = autoBackupEnabled
        self.isConnected = isConnected
        self.hasBackupPassword = hasBackupPassword
        self.now = now
    }
}

/// 健康度评估结果：状态、级别、天数与中文文案。
public struct BackupHealthReport: Equatable, Sendable {
    public let status: BackupHealthStatus
    public let severity: BackupHealthSeverity
    /// 距上次成功备份的整天数；从未成功备份时为 nil。
    public let daysSinceLastSuccess: Int?
    public let title: String
    public let message: String
    /// 「距上次成功备份 N 天」/「从未成功备份」。
    public let lastSuccessText: String

    public init(
        status: BackupHealthStatus,
        severity: BackupHealthSeverity,
        daysSinceLastSuccess: Int?,
        title: String,
        message: String,
        lastSuccessText: String
    ) {
        self.status = status
        self.severity = severity
        self.daysSinceLastSuccess = daysSinceLastSuccess
        self.title = title
        self.message = message
        self.lastSuccessText = lastSuccessText
    }

    /// 正常状态不打扰：只有非健康状态才显示提示条。
    public var shouldShowBanner: Bool { status != .healthy }

    public var isHealthy: Bool { status == .healthy }
}

/// 备份健康度纯函数。
public enum BackupHealth {

    // MARK: 阈值（整天）

    /// 超过 1 天进入「提醒」。
    public static let reminderAfterDays = 2
    /// 达到 7 天进入「警告」。
    public static let warningAfterDays = 7
    /// 达到 30 天视为「已过期」。
    public static let expiredAfterDays = 30

    // MARK: 评估

    /// 评估当前备份健康度。
    ///
    /// 判定优先级：未开启（开关关闭 / 未连接文件夹 / 未设密码）→ 失败（有上次错误）
    /// → 从未备份 → 按距上次成功备份的整天数分档（≤1 正常 / 2–6 提醒 / 7–29 警告 / ≥30 已过期）。
    public static func evaluate(
        _ input: BackupHealthInput,
        calendar: Calendar = .current
    ) -> BackupHealthReport {
        let days = input.lastSuccessAt.map { daysSince($0, now: input.now, calendar: calendar) }
        let lastText = lastSuccessText(days: days)

        // 1. 自动备份未开启或前置条件不满足：不当作「失败」，给出配置指引。
        if !input.autoBackupEnabled || !input.isConnected || !input.hasBackupPassword {
            return BackupHealthReport(
                status: .notEnabled,
                severity: .info,
                daysSinceLastSuccess: days,
                title: "自动备份未开启",
                message: notEnabledMessage(input),
                lastSuccessText: lastText
            )
        }

        // 2. 最近一次备份失败（错误文案非空）。
        if let errorText = normalizedError(input.lastError) {
            return BackupHealthReport(
                status: .failed,
                severity: .critical,
                daysSinceLastSuccess: days,
                title: "上次备份失败",
                message: "\(errorText)（\(lastText)）",
                lastSuccessText: lastText
            )
        }

        // 3. 从未成功备份。
        guard let days else {
            return BackupHealthReport(
                status: .neverBackedUp,
                severity: .warning,
                daysSinceLastSuccess: nil,
                title: "尚未完成首次备份",
                message: "点「立即备份」完成第一次备份，之后会自动增量备份",
                lastSuccessText: lastText
            )
        }

        // 4. 按距上次成功备份的整天数分档。
        if days < reminderAfterDays {
            return BackupHealthReport(
                status: .healthy,
                severity: .normal,
                daysSinceLastSuccess: days,
                title: "备份正常",
                message: "\(lastText)，自动备份已开启",
                lastSuccessText: lastText
            )
        }
        if days < warningAfterDays {
            return BackupHealthReport(
                status: .reminder,
                severity: .warning,
                daysSinceLastSuccess: days,
                title: lastText,
                message: "建议尽快完成一次备份，避免现场证据丢失",
                lastSuccessText: lastText
            )
        }
        if days < expiredAfterDays {
            return BackupHealthReport(
                status: .warning,
                severity: .critical,
                daysSinceLastSuccess: days,
                title: lastText,
                message: "已 \(days) 天未成功备份，请连接充电并尽快备份",
                lastSuccessText: lastText
            )
        }
        return BackupHealthReport(
            status: .expired,
            severity: .critical,
            daysSinceLastSuccess: days,
            title: lastText,
            message: "已超过 \(expiredAfterDays) 天未成功备份，存在证据丢失风险，请立即备份",
            lastSuccessText: lastText
        )
    }

    // MARK: 文案与天数

    /// 距上次成功备份的整天数（本地日历 0 点对 0 点；时钟回拨按 0 处理）。
    public static func daysSince(_ last: Date, now: Date, calendar: Calendar = .current) -> Int {
        let from = calendar.startOfDay(for: last)
        let to = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: from, to: to).day ?? 0
        return max(0, days)
    }

    /// 「距上次成功备份 N 天」/「从未成功备份」。
    public static func lastSuccessText(days: Int?) -> String {
        guard let days else { return "从未成功备份" }
        return "距上次成功备份 \(days) 天"
    }

    private static func normalizedError(_ error: String?) -> String? {
        guard let error else { return nil }
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func notEnabledMessage(_ input: BackupHealthInput) -> String {
        if !input.isConnected && !input.hasBackupPassword {
            return "连接备份文件夹并设置备份密码后，才能开启自动备份"
        }
        if !input.isConnected {
            return "连接备份文件夹后，才能开启自动备份"
        }
        if !input.hasBackupPassword {
            return "设置备份密码后，才能开启自动备份"
        }
        return "开启自动备份，手机丢失或损坏时仍可从备份恢复"
    }
}

// MARK: - 自动备份调度条件（BGProcessingTask 纯逻辑）

/// 后台自动增量备份的调度条件与常量。
///
/// 实际提交/取消 `BGTaskScheduler` 请求在 App 层（`AutoBackupScheduler`），
/// 本类型只负责「该不该调度 / 该不该执行」的判定，方便在 macOS 上单测。
public enum AutoBackupPolicy {

    /// 后台任务标识（必须与 Info.plist 的 `BGTaskSchedulerPermittedIdentifiers` 一致）。
    public static let taskIdentifier = "com.nq9831.ConstructionSafetyCamera.autobackup"

    /// 充电时静默增量：仅当设备接外部电源时由系统调度。
    public static let requiresExternalPower = true

    /// 下次调度最早开始时间距现在的间隔（15 分钟）。
    public static let earliestBeginDelay: TimeInterval = 15 * 60

    /// 是否具备调度条件：自动备份已开启 + 已连接备份文件夹 + 已设置备份密码。
    public static func shouldSchedule(
        autoBackupEnabled: Bool,
        isConnected: Bool,
        hasBackupPassword: Bool
    ) -> Bool {
        autoBackupEnabled && isConnected && hasBackupPassword
    }

    /// 系统回调执行时复核条件：除调度前置条件外，还要求外接电源且未处于低电量模式。
    public static func shouldRun(
        autoBackupEnabled: Bool,
        isConnected: Bool,
        hasBackupPassword: Bool,
        isOnExternalPower: Bool,
        isLowPowerMode: Bool = false
    ) -> Bool {
        guard shouldSchedule(
            autoBackupEnabled: autoBackupEnabled,
            isConnected: isConnected,
            hasBackupPassword: hasBackupPassword
        ) else { return false }
        return isOnExternalPower && !isLowPowerMode
    }

    /// 下一次最早可调度的时刻。
    public static func earliestBeginDate(after now: Date) -> Date {
        now.addingTimeInterval(earliestBeginDelay)
    }
}

// MARK: - 存储体检

/// 本 App 占用明细分类。
public enum StorageCategory: String, CaseIterable, Sendable {
    case originals
    case watermarked
    case videos
    case thumbnails
    case database
    case exportCache
    case other

    /// 界面展示名。
    public var title: String {
        switch self {
        case .originals: "原图"
        case .watermarked: "水印图"
        case .videos: "视频"
        case .thumbnails: "缩略图"
        case .database: "数据库"
        case .exportCache: "导出与临时缓存"
        case .other: "其他"
        }
    }

    /// 如实说明（原图为证据，不默认清理）。
    public var note: String {
        switch self {
        case .originals: "现场取证原片（加密），证据本体，不默认清理"
        case .watermarked: "烧录水印后的成片（加密）"
        case .videos: "巡检录像（加密）"
        case .thumbnails: "明文缩略图缓存，系统可回收"
        case .database: "台账记录与索引"
        case .exportCache: "PDF / ZIP 导出包与播放临时文件"
        case .other: "地图瓦片等其他缓存"
        }
    }
}

/// 一条明细（分类 + 字节数）。
public struct StorageAuditLine: Equatable, Sendable {
    public let category: StorageCategory
    public let bytes: Int64

    public init(category: StorageCategory, bytes: Int64) {
        self.category = category
        self.bytes = bytes
    }
}

/// 存储体检结果（只读统计，不清理任何文件）。
public struct StorageAuditReport: Equatable, Sendable {
    public let originalsBytes: Int64
    public let watermarkedBytes: Int64
    public let videosBytes: Int64
    public let thumbnailsBytes: Int64
    public let databaseBytes: Int64
    public let exportCacheBytes: Int64
    public let otherBytes: Int64

    public init(
        originalsBytes: Int64 = 0,
        watermarkedBytes: Int64 = 0,
        videosBytes: Int64 = 0,
        thumbnailsBytes: Int64 = 0,
        databaseBytes: Int64 = 0,
        exportCacheBytes: Int64 = 0,
        otherBytes: Int64 = 0
    ) {
        self.originalsBytes = originalsBytes
        self.watermarkedBytes = watermarkedBytes
        self.videosBytes = videosBytes
        self.thumbnailsBytes = thumbnailsBytes
        self.databaseBytes = databaseBytes
        self.exportCacheBytes = exportCacheBytes
        self.otherBytes = otherBytes
    }

    /// 合计字节数。
    public var totalBytes: Int64 {
        originalsBytes + watermarkedBytes + videosBytes + thumbnailsBytes
            + databaseBytes + exportCacheBytes + otherBytes
    }

    public func bytes(for category: StorageCategory) -> Int64 {
        switch category {
        case .originals: originalsBytes
        case .watermarked: watermarkedBytes
        case .videos: videosBytes
        case .thumbnails: thumbnailsBytes
        case .database: databaseBytes
        case .exportCache: exportCacheBytes
        case .other: otherBytes
        }
    }

    /// 按固定顺序列出的全部明细。
    public var lines: [StorageAuditLine] {
        StorageCategory.allCases.map { StorageAuditLine(category: $0, bytes: bytes(for: $0)) }
    }

    /// 只保留非零项（界面紧凑展示用）。
    public var nonEmptyLines: [StorageAuditLine] {
        lines.filter { $0.bytes > 0 }
    }
}

/// 存储体检纯函数：按现有沙盒目录结构只读统计占用。
///
/// 目录约定（与 `FileStore` / `AppEnvironment` 一致）：
/// - `Documents/`（`FileStore.root`）：`Photos/original/` 原图、`Photos/watermarked/` 水印图、`Videos/` 视频；
/// - `Caches/thumbs/`：明文缩略图；
/// - `Application Support/*.store`（含 `-wal` / `-shm`）：SwiftData 数据库；
/// - `tmp/`：`Export-*` 导出包、播放/录像临时文件；
/// - 其余归入「其他」。
public enum StorageAudit {

    /// 只读统计。目录不存在时对应分类记 0。
    public static func measure(
        documents: URL,
        caches: URL,
        temporary: URL,
        applicationSupport: URL
    ) -> StorageAuditReport {
        var originals: Int64 = 0
        var watermarked: Int64 = 0
        var videos: Int64 = 0
        var thumbnails: Int64 = 0
        var database: Int64 = 0
        var exportCache: Int64 = 0
        var other: Int64 = 0

        // 1. Documents：按相对路径前缀归类。
        enumerateFiles(in: documents) { relativePath, size in
            if relativePath.hasPrefix("Photos/original/") {
                originals += size
            } else if relativePath.hasPrefix("Photos/watermarked/") {
                watermarked += size
            } else if relativePath.hasPrefix("Videos/") {
                videos += size
            } else {
                other += size
            }
        }

        // 2. Caches：thumbs 为缩略图，其余（地图瓦片等）归其他。
        enumerateFiles(in: caches) { relativePath, size in
            if relativePath.hasPrefix("thumbs/") {
                thumbnails += size
            } else {
                other += size
            }
        }

        // 3. Application Support：SwiftData 主库与 -wal / -shm 伴生文件。
        enumerateFiles(in: applicationSupport) { relativePath, size in
            let name = (relativePath as NSString).lastPathComponent
            if name.hasSuffix(".store") || name.hasSuffix(".store-wal") || name.hasSuffix(".store-shm") {
                database += size
            } else {
                other += size
            }
        }

        // 4. tmp：导出包与临时文件。
        enumerateFiles(in: temporary) { _, size in
            exportCache += size
        }

        return StorageAuditReport(
            originalsBytes: originals,
            watermarkedBytes: watermarked,
            videosBytes: videos,
            thumbnailsBytes: thumbnails,
            databaseBytes: database,
            exportCacheBytes: exportCache,
            otherBytes: other
        )
    }

    /// 人类可读的字节数（B / KB / MB / GB，固定十进制，不随系统区域变化）。
    public static func formattedBytes(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value < 1024 {
            return "\(value) B"
        }
        let kb = Double(value) / 1024
        if kb < 1024 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024
        if mb < 1024 {
            return String(format: "%.1f MB", mb)
        }
        let gb = mb / 1024
        return String(format: "%.2f GB", gb)
    }

    // MARK: 内部枚举

    /// 枚举目录下全部普通文件，回调（相对路径，字节数）。只读，不跟随目录软链接。
    private static func enumerateFiles(in root: URL, _ body: (String, Int64) -> Void) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return }

        // 统一解析软链接（macOS 上 /var 与 /private/var 前缀不同），相对路径才稳定。
        let base = root.resolvingSymlinksInPath()
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let path = url.resolvingSymlinksInPath().path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
            body(relative, Int64(values.fileSize ?? 0))
        }
    }
}
