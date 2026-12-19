import CSCore
import Foundation

// MARK: - 备份包 IO（全部跑在后台执行器）

/// 备份包的读写操作集合：解封装、解密、复制到本地存储区、按相对路径取媒体字节。
///
/// 全部是 `static` 纯函数，不持有可变状态；调用方（`PackageLibraryStore`）
/// 负责线程编排——这些方法跑在全局并发执行器上，绝不占主线程。
/// 错误一律折叠成 `PackageImportError`，界面拿到的都是可以直接展示的语义。
enum PackageIO {

    // MARK: 位置解析

    /// 包内固定文件名（与 App 层 `CloudBackupStore` 的约定一致）。
    private static let manifestName = "manifest.json"
    private static let libraryName = "library.enc"
    private static let keyWrapName = "key.wrap"
    private static let filesPrefix = "files/"

    /// 校验所选 URL 是备份包文件夹（manifest.json 存在且可解码），返回原 URL。
    static func validateBackupFolder(_ url: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PackageImportError.notABackupPackage
        }
        // 尝试读清单：解析失败给出结构化错误。
        _ = try readManifest(from: url)
        return url
    }

    // MARK: 清单与预览

    /// 读取并解码清单。
    static func readManifest(from folder: URL) throws -> BackupManifest {
        let url = folder.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PackageImportError.notABackupPackage
        }
        do {
            let data = try Data(contentsOf: url)
            return try BackupManifest.decode(from: data)
        } catch let error as BackupFormatError {
            throw PackageImportError.malformed(describe(error))
        } catch {
            throw PackageImportError.ioFailed("读取 manifest.json 失败：\(error.localizedDescription)")
        }
    }

    /// 读预览：清单 + 是否带 key.wrap（决定密码弹窗要拦住用户先输密码）。
    static func preview(from folder: URL) throws -> PackagePreview {
        let manifest = try readManifest(from: folder)
        let hasKeyWrap = FileManager.default.fileExists(
            atPath: folder.appendingPathComponent(keyWrapName).path
        )
        return PackagePreview(manifest: PackageManifestSummary(manifest: manifest), hasKeyWrap: hasKeyWrap)
    }

    // MARK: 解封装与解密

    /// 用备份密码解出主密钥（PBKDF2 + AES-GCM，全部复用 CSCore `BackupKeyWrapper`）。
    static func masterKey(from folder: URL, password: String) throws -> Data {
        let url = folder.appendingPathComponent(keyWrapName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PackageImportError.malformed("备份包缺少 key.wrap，无法解密（该包可能未设置备份密码）")
        }
        do {
            let envelopeData = try Data(contentsOf: url)
            let envelope = try KeyWrapEnvelope.decode(from: envelopeData)
            return try BackupKeyWrapper.unwrap(envelope, password: password)
        } catch BackupKeyError.wrongPassword {
            throw PackageImportError.wrongPassword
        } catch let error as BackupKeyError {
            throw PackageImportError.malformed("密钥封装不识别：\(error)")
        } catch let error as BackupFormatError {
            throw PackageImportError.malformed(describe(error))
        } catch {
            throw PackageImportError.ioFailed("读取 key.wrap 失败：\(error.localizedDescription)")
        }
    }

    /// 解密 library.enc 并解码全库快照。主密钥不匹配时给出明确错误。
    static func loadPayload(from folder: URL, masterKey: Data) throws -> LibraryPayload {
        try loadSnapshot(from: folder, masterKey: masterKey).payload
    }

    /// 解密 library.enc，一次解出主快照 + 扩展字段视图（共享同一次解密）。
    static func loadSnapshot(
        from folder: URL,
        masterKey: Data
    ) throws -> (payload: LibraryPayload, extended: ExtendedSnapshot) {
        let url = folder.appendingPathComponent(libraryName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PackageImportError.malformed("备份包缺少 library.enc，库快照缺失")
        }
        do {
            let cipher = try Data(contentsOf: url)
            let crypto = try FileCrypto(keyData: masterKey)
            let plain = try crypto.decrypt(cipher)
            let payload = try LibraryPayload.decode(from: plain)
            return (payload, ExtendedSnapshot.decode(fromPlain: plain))
        } catch let error as BackupFormatError {
            throw PackageImportError.malformed(describe(error))
        } catch {
            // GCM 认证失败 = 密钥不符或密文损坏，如实报告，绝不带病解析。
            throw PackageImportError.malformed("库快照解密失败（密钥不符或数据损坏）：\(error.localizedDescription)")
        }
    }

    // MARK: 本地复制

    /// 把备份包复制进本地存储目录，返回总字节数。`onProgress` 按已完成字节回调（0…total）。
    ///
    /// 复制是**整包**的：清单、密钥封装、库快照与全部媒体密文——之后管理台
    /// 完全依赖本地副本工作，源文件夹移走/移动硬盘拔掉都不影响。
    static func copyPackage(
        from source: URL,
        to destination: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws -> Int64 {
        let fileManager = FileManager.default
        // 清掉残留（重试导入的幂等前提），再重建目录。
        try? fileManager.removeItem(at: destination)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)

        // 枚举全部文件并累计总字节，进度才有分母。
        var entries: [(source: URL, relative: String, bytes: Int64)] = []
        guard let enumerator = fileManager.enumerator(
            at: source,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]
        ) else {
            throw PackageImportError.ioFailed("无法枚举备份包内容：\(source.lastPathComponent)")
        }
        var totalBytes: Int64 = 0
        // 两侧都用 standardizedFileURL：枚举器给出的子项路径会解析符号链接
        // （/var → /private/var），与未标准化的 source.path 拼不上前缀，
        // 相对路径就会带上 /private 残渣（曾在 /var 临时目录里真实触发）。
        let sourcePath = source.standardizedFileURL.path
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else {
                continue
            }
            if values.isDirectory == true { continue }
            let itemPath = item.standardizedFileURL.path
            let relative = itemPath.hasPrefix(sourcePath + "/")
                ? String(itemPath.dropFirst(sourcePath.count + 1))
                : item.lastPathComponent
            let bytes = Int64(values.fileSize ?? 0)
            entries.append((item, relative, bytes))
            totalBytes += bytes
        }

        var completed: Int64 = 0
        for entry in entries {
            let target = destination.appendingPathComponent(entry.relative)
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try copyFile(from: entry.source, to: target)
            completed += entry.bytes
            onProgress?(completed, totalBytes)
        }
        return totalBytes
    }

    /// 单文件复制（原子写临时名 + 替换，避免半截文件）。
    private static func copyFile(from source: URL, to target: URL) throws {
        let data = try Data(contentsOf: source)
        try data.write(to: target, options: .atomic)
    }

    // MARK: 媒体读取（只读本地副本）

    /// 读取本地副本里某条库内相对路径的媒体字节，并解密为明文。
    ///
    /// `relPath` 是库内相对路径（如 `Photos/original/<captureId>.enc`，
    /// 与 `PhotoDTO.originalPath` 同语义）；按备份包格式规范 v1，本地副本里
    /// 对应 `files/<relPath>`。兼容回退：规范 v1 定稿**之前**的拍摄端有个
    /// 「上传漏 files/ 前缀」的缺陷（main 上 e8319de 修复），那种包的媒体
    /// 密文在顶层——`files/` 下找不到就退回顶层试一次，救回旧包的媒体。
    static func readMedia(
        folder: URL,
        relPath: String,
        masterKey: Data
    ) throws -> Data {
        guard let fileURL = locateMedia(folder: folder, relPath: relPath) else {
            throw PackageImportError.ioFailed("备份包内缺少文件：\(relPath)")
        }
        let cipher = try Data(contentsOf: fileURL)
        let crypto = try FileCrypto(keyData: masterKey)
        return try crypto.decrypt(cipher)
    }

    /// 媒体密文的定位：优先规范 v1 的 `files/<relPath>`，回退修复前的顶层 `<relPath>`。
    ///
    /// 纵深防御：`relPath` 目前只来自已通过 AES-GCM 认证的库快照（`library.enc` 解密后的
    /// `PhotoDTO.originalPath`），尚不可被外部直接构造利用；但 `manifest.json` 本身是未认证
    /// 明文，一旦将来任何调用方改为传入未经校验的路径，这里仍需挡住 `../../etc/passwd`
    /// 之类的逃逸，而不是假定上游永远干净。
    private static func locateMedia(folder: URL, relPath: String) -> URL? {
        guard isSafeRelativePath(relPath) else { return nil }
        let underFiles = folder
            .appendingPathComponent(filesPrefix)
            .appendingPathComponent(relPath)
        if let resolved = resolvedURL(underFiles, mustBeWithin: folder) {
            return resolved
        }
        let topLevel = folder.appendingPathComponent(relPath)
        if let resolved = resolvedURL(topLevel, mustBeWithin: folder) {
            return resolved
        }
        return nil
    }

    /// 拒绝绝对路径与任何 `..` 分段——合法的库内相对路径（如
    /// `Photos/original/<captureId>.enc`）里不会出现这两种形式。
    private static func isSafeRelativePath(_ relPath: String) -> Bool {
        guard !relPath.isEmpty, !relPath.hasPrefix("/") else { return false }
        return !relPath.split(separator: "/").contains("..")
    }

    /// 解析后的真实路径必须确实落在 `folder` 内部（标准化路径以吃掉符号链接差异），
    /// 文件不存在或越界一律当作「找不到」处理，不泄露越界路径是否存在。
    private static func resolvedURL(_ candidate: URL, mustBeWithin folder: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        let folderPath = folder.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        guard candidatePath == folderPath || candidatePath.hasPrefix(folderPath + "/") else {
            return nil
        }
        return candidate
    }

    // MARK: 指纹

    /// 导入去重指纹：同一设备同一时刻同一规模的包视为同一个。
    /// （清单没有内容哈希字段，用元数据组合近似；误判概率可忽略。）
    static func fingerprint(of summary: PackageManifestSummary) -> String {
        "\(summary.deviceName)|\(summary.createdAt.timeIntervalSince1970)|\(summary.recordCount)|\(summary.totalBytes)"
    }

    /// 把 CSCore 的格式错误翻译成一句话（错误链太深时界面不需要细节）。
    private static func describe(_ error: BackupFormatError) -> String {
        switch error {
        case .unsupportedFormatVersion(let v): "清单版本 \(v) 不受支持"
        case .unsupportedSchemaVersion(let v): "库快照版本 \(v) 不受支持"
        case .unsupportedKeyWrapVersion(let v): "密钥封装版本 \(v) 不受支持"
        case .malformed(let detail): detail
        case .missingFile(let name): "备份包缺少 \(name)"
        }
    }
}
