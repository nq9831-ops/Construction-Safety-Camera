import CSCore
import Foundation

// MARK: - 已导入备份包

/// 一个已导入到本地的备份包（`.cscbackup` 文件夹）的登记条目。
///
/// 备份包的**实际形态是文件夹**（CSCore `BackupManifest` 的约定）：
///
///     manifest.json   —— 清单（人类可读）
///     library.enc     —— 全库快照密文
///     key.wrap        —— 备份密码封装的主密钥
///     files/…         —— 照片/视频密文，保持库内相对路径
///
/// 导入 = 把整个文件夹复制到本机存储区（「本地临时只读库」），解出主密钥后
/// 存进本机钥匙串，台账/预览/验真都只读这个本地副本——原始备份包之后移走
/// 也不影响管理台使用。
///
/// 本结构只存**元数据**（纯值、可编码），媒体与库内容在磁盘上，由
/// `PackageLibraryStore` 按需加载。
struct ImportedPackage: Identifiable, Codable, Equatable {

    /// 唯一 id（本地存储目录名、钥匙串账户名都用它）。
    let id: String
    /// 导入时刻（列表按它排序，最新在上）。
    let importedAt: Date
    /// 备份包清单信息（给人看：哪台设备、什么时候备的、多大）。
    var manifestCreatedAt: Date
    var deviceName: String
    var appVersion: String
    var recordCount: Int
    var fileCount: Int
    var totalBytes: Int64
    /// 导入时备份包源文件夹的显示名（`.cscbackup` 文件夹名）。
    let sourceFolderName: String

    var displayName: String {
        let formatter = MSFormat.minuteTimestamp
        return "\(deviceName) · \(formatter.format(manifestCreatedAt))"
    }

    /// 本地存储目录（Application Support/MacStation/Library/<id>）。
    var localDirectory: URL {
        PackagePaths.packageDirectory(id: id)
    }
}

// MARK: - 本地存储路径

/// 管理台本机存储区的路径约定。唯一入口，改布局只改这里。
enum PackagePaths {

    /// 本机存储根：Application Support/MacStation。
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MacStation", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
    }

    /// 索引文件（已导入包的登记表）。
    static var indexFile: URL {
        root.appendingPathComponent("index.json")
    }

    /// 单个备份包的本地目录。
    static func packageDirectory(id: String) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }
}

// MARK: - 导入预览

/// 密码弹窗前给用户确认的摘要（这包是哪台设备、多大、多少条、有没有密码封装）。
struct PackagePreview: Equatable {
    let manifest: PackageManifestSummary
    /// 备份包里是否带 key.wrap。无封装 = 无密码（主密钥为空包或未启用密码）。
    let hasKeyWrap: Bool
}

/// 清单摘要（避免把整个 `BackupManifest` 暴露给界面层）。
struct PackageManifestSummary: Equatable {
    let createdAt: Date
    let deviceName: String
    let appVersion: String
    let recordCount: Int
    let fileCount: Int
    let totalBytes: Int64

    init(
        createdAt: Date,
        deviceName: String,
        appVersion: String,
        recordCount: Int,
        fileCount: Int,
        totalBytes: Int64
    ) {
        self.createdAt = createdAt
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.recordCount = recordCount
        self.fileCount = fileCount
        self.totalBytes = totalBytes
    }

    init(manifest: BackupManifest) {
        self.init(
            createdAt: manifest.createdAt,
            deviceName: manifest.deviceName,
            appVersion: manifest.appVersion,
            recordCount: manifest.recordCount,
            fileCount: manifest.files.count,
            totalBytes: manifest.totalByteCount
        )
    }
}

// MARK: - 导入错误

/// 导入失败的语义错误。界面按 case 给出明确文案，绝不静默失败。
enum PackageImportError: LocalizedError, Equatable {
    /// 所选文件夹不是备份包（缺 manifest.json）。
    case notABackupPackage
    /// 清单/快照/信封的格式版本不认识或结构损坏。参数为可定位的说明。
    case malformed(String)
    /// 备份密码不正确（`BackupKeyError.wrongPassword` 对外的统一语义）。
    case wrongPassword
    /// 备份包已被导过且仍在本机（按 id/内容指纹判断）——避免同名重复。
    case alreadyImported(existing: ImportedPackage)
    /// 本地复制或读写出错。
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .notABackupPackage:
            return "所选文件夹不是备份包：缺少 manifest.json。请选择 .cscbackup 备份包（一个包含清单、库快照与照片的文件夹）。"
        case .malformed(let detail):
            return "备份包格式无法识别：\(detail)"
        case .wrongPassword:
            return "备份密码不正确"
        case .alreadyImported(let existing):
            return "该备份包已于 \(MSFormat.minute(existing.importedAt)) 导入（「\(existing.displayName)」），无需重复导入。"
        case .ioFailed(let detail):
            return "本地存储失败：\(detail)"
        }
    }
}
