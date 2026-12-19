import CryptoKit
import Foundation

// MARK: - 错误

/// 备份包格式错误。清单缺失、版本不认识、结构损坏时抛出。
///
/// 版本校验是硬规则：不认识的版本**明确报错**而不是带病解析——
/// 备份是最后的退路，把不认识的包猜一半再写回库里，比直接失败危险得多。
public enum BackupFormatError: Error, Equatable {
    /// 清单的格式版本本实现不认识。参数为实际读到的版本号。
    case unsupportedFormatVersion(Int)
    /// 库快照（library.enc 明文）的 schema 版本本实现不认识。
    case unsupportedSchemaVersion(Int)
    /// 密钥封装（key.wrap）结构本实现不认识。
    case unsupportedKeyWrapVersion(Int)
    /// JSON 结构损坏、字段缺失等无法解析的情况。参数为便于定位的说明。
    case malformed(String)
    /// 备份包内缺少必需文件（manifest.json / library.enc / key.wrap）。参数为文件名。
    case missingFile(String)
}

// MARK: - 文件条目

/// 备份包内单个媒体文件的登记条目。
///
/// `path` 记录的是**库内相对路径**（如 `Photos/original/<captureId>.enc`），
/// 不含备份包的 `files/` 前缀——前缀知识归打包方（编排器）所有，
/// 清单本身保持与库一致的语义，恢复时才能直接对上 `FileAsset.relPath`。
public struct BackupFileEntry: Codable, Equatable, Sendable {
    /// 库内相对路径。
    public var path: String
    /// 字节数（密文）。
    public var byteCount: Int
    /// 密文 SHA-256（小写 hex）。对**密文**算而不是明文：备份包里只有密文，
    /// 任何人拿到包都能复算校验，不需要密钥。
    public var sha256: String

    public init(path: String, byteCount: Int, sha256: String) {
        self.path = path
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

// MARK: - 清单

/// 备份包清单（`manifest.json` 的内容）。
///
/// 备份包是一个文件夹：
///
///     manifest.json   —— 本结构，人类可读（pretty JSON），随时可核对
///     library.enc     —— 全部业务数据（SwiftData 15 实体）序列化后的密文
///     key.wrap        —— 被备份密码封装的主密钥材料
///     files/…         —— 照片/视频密文原样复制，保持库内相对路径
///
/// 缩略图不进备份包：恢复后可由原图重建（见 `BackupThumbnailRebuilder`）。
/// 增量备份依据远端现有清单与本机清单的差异决定要上传的文件，每轮结束重写清单。
public struct BackupManifest: Codable, Equatable, Sendable {

    /// 当前写入的格式版本。读取时只认这个版本，其余明确报错。
    public static let currentFormatVersion = 1

    /// 格式版本号。将来结构变化必须递增，并在读取端为新旧版本分别写转换逻辑。
    public var formatVersion: Int
    /// 清单生成时间（本轮备份结束时刻）。
    public var createdAt: Date
    /// 生成备份的设备名。新手机上恢复时帮用户确认「这是哪台手机的备份」。
    public var deviceName: String
    /// 生成备份的 App 版本（如 `0.1.0 (12)`）。
    public var appVersion: String
    /// 库快照里的记录总数（15 个实体的记录之和；旧备份缺失新实体的键时按 12 个实体计）。
    public var recordCount: Int
    /// `files/` 下的媒体文件条目。`path` 为库内相对路径（不含 `files/` 前缀）。
    public var files: [BackupFileEntry]
    /// 证据链摘要（批次 E 追加的可选字段）：算法 / 存量锚点 / 链头 / 条数 / 时间。
    ///
    /// 向后兼容铁律：追加字段一律 optional + `decodeIfPresent`，不 bump
    /// `formatVersion`；为 nil 时 JSON 中整个键省略，旧包与既有测试向量不受影响。
    public var evidenceChain: EvidenceChainSummary?

    public init(
        createdAt: Date,
        deviceName: String,
        appVersion: String,
        recordCount: Int,
        files: [BackupFileEntry],
        evidenceChain: EvidenceChainSummary? = nil
    ) {
        self.formatVersion = BackupManifest.currentFormatVersion
        self.createdAt = createdAt
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.recordCount = recordCount
        self.files = files
        self.evidenceChain = evidenceChain
    }

    /// 包内媒体文件的总字节数（密文）。用于恢复前给用户预估体积。
    public var totalByteCount: Int64 {
        files.reduce(0) { $0 + Int64($1.byteCount) }
    }

    // MARK: 编解码

    /// 编码为 manifest.json 的字节。pretty + sortedKeys：备份包要经得起人眼核对，
    /// 排序键让两次生成的清单在 diff 工具里可读。
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// 从字节解码清单，并做版本校验。
    ///
    /// - Throws: `BackupFormatError.unsupportedFormatVersion`（版本不认识）或
    ///   `BackupFormatError.malformed`（结构损坏）。
    public static func decode(from data: Data) throws -> BackupManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let manifest = try decoder.decode(BackupManifest.self, from: data)
            guard manifest.formatVersion == currentFormatVersion else {
                throw BackupFormatError.unsupportedFormatVersion(manifest.formatVersion)
            }
            return manifest
        } catch let error as BackupFormatError {
            throw error
        } catch {
            throw BackupFormatError.malformed("manifest.json 无法解析：\(error.localizedDescription)")
        }
    }
}
