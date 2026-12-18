import Foundation

// MARK: - 上传计划

/// 增量备份计划：对照远端现有清单，算出哪些文件需要上传。
public struct UploadPlan: Equatable, Sendable {
    /// 需要上传的文件（远端缺失，或远端有同名文件但哈希不同）。
    public var filesToUpload: [BackupFileEntry]
    /// 远端已有且哈希一致、本轮跳过的条数。
    public var unchangedCount: Int

    public init(filesToUpload: [BackupFileEntry], unchangedCount: Int) {
        self.filesToUpload = filesToUpload
        self.unchangedCount = unchangedCount
    }

    /// 本轮要传输的字节数（不含清单与库快照，那两样每轮必传，由编排器另行计入）。
    public var totalByteCount: Int64 {
        filesToUpload.reduce(0) { $0 + Int64($1.byteCount) }
    }
}

// MARK: - 恢复计划

/// 恢复计划：对照本机现有文件，算出哪些文件需要从备份包下载。
public struct RestorePlan: Equatable, Sendable {
    /// 需要下载的文件（本机缺失，或本机有同名文件但哈希与清单不同）。
    public var filesToDownload: [BackupFileEntry]
    /// 本机已有且哈希与清单一致、无需下载的条数。
    public var alreadyPresentCount: Int

    public init(filesToDownload: [BackupFileEntry], alreadyPresentCount: Int) {
        self.filesToDownload = filesToDownload
        self.alreadyPresentCount = alreadyPresentCount
    }

    /// 需要下载的字节数。
    public var totalByteCount: Int64 {
        filesToDownload.reduce(0) { $0 + Int64($1.byteCount) }
    }
}

// MARK: - 计划器

/// 增量计划的纯函数：只吃「文件条目数组」，不触碰文件系统与网络，
/// 单测可以覆盖全部分支（空目录、部分缺失、内容变更）。
///
/// 哈希是对**密文字节**算的：同一明文加密两次密文不同（GCM 随机 nonce），
/// 所以「哈希一致」当且仅当字节逐位一致——这正是增量判断需要的语义。
public enum BackupPlanner {

    /// 备份方向：本机清单 vs 远端现有清单 → 要上传的文件。
    ///
    /// - Parameters:
    ///   - local: 本机全部密文文件的条目（本轮备份的目标状态）。
    ///   - remote: 远端现有清单；`nil` 表示远端是空目录（全量上传）。
    public static func planUpload(local: [BackupFileEntry], remote: BackupManifest?) -> UploadPlan {
        var remoteByPath: [String: String] = [:]
        if let remote {
            for entry in remote.files {
                remoteByPath[entry.path] = entry.sha256
            }
        }
        var toUpload: [BackupFileEntry] = []
        var unchanged = 0
        for entry in local {
            if remoteByPath[entry.path] == entry.sha256 {
                unchanged += 1
            } else {
                toUpload.append(entry)
            }
        }
        return UploadPlan(filesToUpload: toUpload, unchangedCount: unchanged)
    }

    /// 恢复方向：远端清单 vs 本机现有文件条目 → 要下载的文件。
    ///
    /// - Parameters:
    ///   - manifest: 备份包清单（恢复的目标状态）。
    ///   - local: 本机同路径文件的条目（缺失的路径不在其中）。
    public static func planRestore(manifest: BackupManifest, local: [BackupFileEntry]) -> RestorePlan {
        var localByPath: [String: String] = [:]
        for entry in local {
            localByPath[entry.path] = entry.sha256
        }
        var toDownload: [BackupFileEntry] = []
        var present = 0
        for entry in manifest.files {
            if localByPath[entry.path] == entry.sha256 {
                present += 1
            } else {
                toDownload.append(entry)
            }
        }
        return RestorePlan(filesToDownload: toDownload, alreadyPresentCount: present)
    }
}
