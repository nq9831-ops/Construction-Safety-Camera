import Foundation

/// 通过系统「文件」App 选定的文件夹作为备份存储位置。
///
/// 用户选的文件夹可以是 iCloud 云盘，也可以是任何接入了「文件」App 的网盘
/// （百度网盘、坚果云等）——上传/下载由系统与对应网盘 App 在后台完成，
/// 本类只负责把字节**正确、原子、可协调地**写进去 / 读出来。
///
/// 访问链条（每次读写都要走全）：
/// 1. 连接时从文档选择器给的 URL 生成 security-scoped bookmark 并持久化
///    （UserDefaults 存的是书签数据，不是凭据，文件夹本身由用户显式授权）；
/// 2. 每次访问前 `URL(resolvingBookmarkData:)` 还原 URL，再
///    `startAccessingSecurityScopedResource()` 拿回授权，用完立即归还；
/// 3. 读写包在 `NSFileCoordinator` 里：iCloud 云盘与文件提供方要靠协调器
///    触发未落地文件的物化与已改文件的上传，绕过它会出现「写进去了但云端没同步」。
///
/// 线程说明：`bookmarkData` / `isConnected` 只在主线程（CloudBackupStore）改写，
/// 读写方法本身跑在后台执行器上只读快照——用 `@unchecked Sendable` 如实标注，
/// 这是本期唯一的共享可变状态，且为 Bool / Data 的窄竞争窗口。
final class FilesFolderProvider: CloudBackupProvider, @unchecked Sendable {

    /// 书签持久化键。
    static let bookmarkDefaultsKey = "csc.backup.folderBookmark"

    /// 分块读写的大小（1 MiB）：进度回调的粒度，也是单次内存拷贝的峰值。
    private static let chunkSize = 1 << 20

    let name = "文件夹（文件 App）"

    /// 连接状态快照。只有主线程写，读写线程只读。
    private(set) var isConnected = false
    private var bookmarkData: Data?

    init() {
        restoreConnection()
    }

    // MARK: - 连接管理

    /// 用文档选择器返回的 URL 建立连接：生成安全作用域书签并持久化，
    /// 之后每次冷启动靠书签还原访问权。
    func connect(to url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: .minimalBookmark)
        UserDefaults.standard.set(data, forKey: Self.bookmarkDefaultsKey)
        bookmarkData = data
        isConnected = true
    }

    /// 断开连接：清掉持久化书签（不删除备份包内容）。
    func disconnect() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkDefaultsKey)
        bookmarkData = nil
        isConnected = false
    }

    /// 已连接文件夹的展示名（设置页「存储位置」行的值）。
    var connectedFolderName: String? {
        guard bookmarkData != nil else { return nil }
        return resolvedURL()?.lastPathComponent
    }

    /// 冷启动还原上次的连接。书签失效（文件夹被删）按未连接处理并清掉残留书签。
    func restoreConnection() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkDefaultsKey) else { return }
        do {
            _ = try Self.resolveBookmark(data)
            bookmarkData = data
            isConnected = true
        } catch {
            UserDefaults.standard.removeObject(forKey: Self.bookmarkDefaultsKey)
            bookmarkData = nil
            isConnected = false
        }
    }

    // MARK: - 传输（CloudBackupProvider）

    func upload(
        data: Data,
        to remotePath: String,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        try Task.checkCancellation()
        try coordinatedWrite { base in
            let target = base.appendingPathComponent(remotePath)
            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard fileManager.createFile(atPath: target.path, contents: nil) else {
                throw BackupProviderError.coordinationFailed("无法创建 \(remotePath)")
            }
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }

            // 分块写出：进度按真实落盘字节回报，取消检查块块都有。
            let total = max(data.count, 1)
            var offset = 0
            if data.isEmpty {
                onProgress?(1)
                return
            }
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + Self.chunkSize, data.count)
                try handle.write(contentsOf: data.subdata(in: offset..<end))
                offset = end
                onProgress?(Double(offset) / Double(total))
            }
        }
    }

    func download(
        from remotePath: String,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> Data {
        try Task.checkCancellation()
        return try coordinatedRead { base in
            let target = base.appendingPathComponent(remotePath)
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: target.path) else {
                throw BackupProviderError.fileNotFound(remotePath)
            }
            let attributes = try fileManager.attributesOfItem(atPath: target.path)
            let total = max((attributes[.size] as? Int) ?? 1, 1)
            let handle = try FileHandle(forReadingFrom: target)
            defer { try? handle.close() }

            var result = Data()
            while true {
                try Task.checkCancellation()
                guard let piece = try handle.read(upToCount: Self.chunkSize), !piece.isEmpty else { break }
                result.append(piece)
                onProgress?(min(1, Double(result.count) / Double(total)))
            }
            return result
        }
    }

    func listFiles() async throws -> [String] {
        try coordinatedRead { base in
            let fileManager = FileManager.default
            guard let enumerator = fileManager.enumerator(at: base, includingPropertiesForKeys: nil) else {
                throw BackupProviderError.coordinationFailed("无法枚举备份文件夹")
            }
            var paths: [String] = []
            for case let url as URL in enumerator {
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    let relative = url.path.hasPrefix(base.path + "/")
                        ? String(url.path.dropFirst(base.path.count + 1))
                        : url.lastPathComponent
                    paths.append(relative)
                }
            }
            return paths
        }
    }

    func deleteFile(at remotePath: String) async throws {
        try coordinatedWrite { base in
            let target = base.appendingPathComponent(remotePath)
            do {
                try FileManager.default.removeItem(at: target)
            } catch let error as NSError where error.code == NSFileNoSuchFileError {
                // 文件本来就不存在按幂等成功处理。
            }
        }
    }

    // MARK: - 安全作用域访问

    /// 在安全作用域 + NSFileCoordinator 读协调里执行 `body`。
    private func coordinatedRead<T>(_ body: (URL) throws -> T) throws -> T {
        try withAccess { url in
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var outcome: Result<T, Error>?
            var coordinationError: NSError?
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
                outcome = Result { try body(coordinatedURL) }
            }
            return try Self.finish(outcome: outcome, coordinationError: coordinationError)
        }
    }

    /// 在安全作用域 + NSFileCoordinator 写协调里执行 `body`。
    private func coordinatedWrite(_ body: (URL) throws -> Void) throws {
        try withAccess { url in
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var outcome: Result<Void, Error>?
            var coordinationError: NSError?
            coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
                outcome = Result { try body(coordinatedURL) }
            }
            _ = try Self.finish(outcome: outcome, coordinationError: coordinationError)
        }
    }

    /// 还原书签 → 拿回安全作用域 → 执行 → 归还作用域。
    private func withAccess<T>(_ body: (URL) throws -> T) throws -> T {
        guard let data = bookmarkData else { throw BackupProviderError.notConnected }
        let (url, stale) = try Self.resolveBookmark(data)
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard started || !stale else { throw BackupProviderError.bookmarkStale }
        return try body(url)
    }

    private static func resolveBookmark(_ data: Data) throws -> (URL, Bool) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        return (url, stale)
    }

    private func resolvedURL() -> URL? {
        guard let data = bookmarkData else { return nil }
        return try? Self.resolveBookmark(data).0
    }

    /// 汇总协调结果：body 的错误优先（它才是业务失败的原因），协调失败兜底。
    private static func finish<T>(outcome: Result<T, Error>?, coordinationError: NSError?) throws -> T {
        if let outcome {
            return try outcome.get()
        }
        if let coordinationError {
            throw BackupProviderError.coordinationFailed(coordinationError.localizedDescription)
        }
        throw BackupProviderError.coordinationFailed("协调器未执行访问闭包")
    }
}
