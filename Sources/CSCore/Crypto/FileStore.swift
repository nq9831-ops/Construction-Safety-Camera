import Foundation

/// 沙盒文件存取错误。
public enum FileStoreError: Error, Equatable {
    /// 相对路径为空或只由分隔符构成，无法定位任何文件。
    case invalidRelativePath(String)
    /// 相对路径试图逃出沙盒根目录：绝对路径或含 `..` 段。
    case pathEscapesRoot(String)
    /// 目标文件不存在。
    case fileNotFound(String)
}

/// 沙盒文件存取器。
///
/// 只认得相对路径：根目录在构造时注入，调用方给的是 `original/a.heic` 这类相对路径
/// （语义同 `FileAsset.relPath`），因此业务层不接触沙盒绝对路径，迁移或改根目录时无需改调用点。
///
/// 写入走「同目录临时文件 + 原子替换」：进程在写盘中途被杀，旧文件仍完整，
/// 不会留下半截照片；覆盖写时以 `replaceItemAt` 落地，同样保证原子。
///
/// 本类型只收发 `Data` 字节，不关心内容是明文还是密文——加密由调用方（FileCrypto）负责。
public struct FileStore: Sendable {
    /// 沙盒内照片根目录（如 `Documents/Photos`）。
    public let root: URL

    public init(rootURL: URL) {
        self.root = rootURL
    }

    /// 兼容别名：`FileStore(root:)`，与 `init(rootURL:)` 等价。
    public init(root: URL) {
        self.init(rootURL: root)
    }

    // MARK: - 主接口

    /// 写入字节，自动建中间目录。目标已存在时原子替换。
    ///
    /// - Parameters:
    ///   - data: 要落盘的字节（密文或明文，本层不关心）。
    ///   - relPath: 相对根目录的相对路径，不得为绝对路径或含 `..` 越界段。
    public func write(_ data: Data, to relPath: String) throws {
        let target = try resolve(relPath)
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // 临时文件与目标同目录，避免跨卷移动失败（跨卷 moveItem 会退化为拷贝+删除，非原子）。
        let temporary = directory.appendingPathComponent(
            "\(target.lastPathComponent).tmp-\(UUID().uuidString)"
        )
        // 任一步失败都不留临时文件；成功时临时文件已被 move/replace 消费，这里是无害的空操作。
        defer { try? FileManager.default.removeItem(at: temporary) }

        try data.write(to: temporary, options: .atomic)

        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: target)
        }

        #if os(iOS)
        // PRD §4.4：密文照片不随 iCloud 备份上云。排除标记是文件级属性，
        // 「原子替换」会把它丢掉，所以每次写完都要重设一次。
        // 失败不抛出：文件已安全落盘，备份标记失败不应打断拍摄流程。
        var flagged = target
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? flagged.setResourceValues(resourceValues)
        #endif
    }

    /// 读回相对路径对应文件的字节。
    public func read(relPath: String) throws -> Data {
        let target = try resolve(relPath)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw FileStoreError.fileNotFound(relPath)
        }
        return try Data(contentsOf: target)
    }

    // MARK: - 兼容别名（保持既有调用点源码可用）

    /// 兼容别名，等价于 `write(_:to:)`。
    public func save(_ data: Data, relativePath: String) throws {
        try write(data, to: relativePath)
    }

    /// 兼容别名，等价于 `read(relPath:)`。
    public func load(relativePath: String) throws -> Data {
        try read(relPath: relativePath)
    }

    /// 文件是否存在。
    public func exists(relativePath: String) throws -> Bool {
        try FileManager.default.fileExists(atPath: resolve(relativePath).path)
    }

    /// 删除文件。文件不存在不算失败，便于幂等清理。
    public func delete(relativePath: String) throws {
        let target = try resolve(relativePath)
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        try FileManager.default.removeItem(at: target)
    }

    // MARK: - 路径闸门

    /// 把相对路径解析为根目录下的绝对 URL，并挡住越界写法。
    private func resolve(_ relPath: String) throws -> URL {
        guard !relPath.isEmpty, !relPath.contains("\0") else {
            throw FileStoreError.invalidRelativePath(relPath)
        }
        if relPath.hasPrefix("/") {
            throw FileStoreError.pathEscapesRoot(relPath)
        }
        let components = relPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else {
            throw FileStoreError.invalidRelativePath(relPath)
        }
        if components.contains("..") {
            throw FileStoreError.pathEscapesRoot(relPath)
        }
        return root.appendingPathComponent(relPath)
    }
}
