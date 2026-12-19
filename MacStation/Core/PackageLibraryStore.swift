import CSCore
import CryptoKit
import Foundation

// MARK: - 索引文件

/// 本机已导入备份包的登记表（index.json 的结构）。
private struct PackageIndex: Codable {
    var packages: [ImportedPackage] = []
    var activeID: String?
}

// MARK: - 导入进度

/// 导入流程的阶段。每个状态都有对应界面文案，零歧义、不静默失败。
enum ImportPhase: Equatable {
    /// 无任务。
    case idle
    /// 正在读清单做预览。
    case validating
    /// 需要密码（弹窗）。携带预览摘要。
    case awaitingPassword(PackagePreview)
    /// 复制到本地存储区。参数：0…1、已完成字节、总字节。
    case importing(progress: Double, completedBytes: Int64, totalBytes: Int64)
    /// 失败。参数是可直接展示的原因。
    case failed(String)
    /// 导入完成。
    case succeeded
}

// MARK: - 库加载阶段

/// 当前激活备份包的库加载状态。
enum PayloadPhase: Equatable {
    /// 没有激活包。
    case empty
    /// 后台解码中。
    case loading
    /// 就绪（`activePayload` 非 nil）。
    case ready
    /// 主密钥不在本机钥匙串，需要密码重新解锁（罕见：钥匙串被清理后）。
    case locked
    /// 解码失败（包损坏 / 版本不认识）。
    case failed(String)
}

// MARK: - 进度节流器

/// 线程安全的时间节流（复制进度回调来自后台线程，@Published 只能主线程写）。
final class PublishThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval

    init(interval: TimeInterval = 0.1) {
        self.interval = interval
    }

    /// 到间隔才放行。放行的这一刻即记录时间。
    func shouldPublish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}

// MARK: - 库总控

/// 管理台的总控：备份包的导入、切换、移除，与当前只读库的加载。
///
/// 「本地临时只读库」的语义：
/// - 导入时把备份包**整体复制**到本机存储区（Application Support/MacStation/Library/<id>），
///   解出的主密钥存进本机钥匙串（`ThisDeviceOnly`，与 App 侧 KEK 同一安全边界）；
/// - 台账/预览/验真只从解密后的快照（`LibraryPayload`）**读**，绝不写回；
/// - 快照密文（library.enc）与媒体密文（files/）留在本地副本里，随时可重解。
///
/// 线程纪律与 App 侧 `CloudBackupStore` 同款：`@Published` 只在主线程写，
/// 文件 IO 与加解密全部在后台执行器上完成。
@MainActor
final class PackageLibraryStore: ObservableObject {

    // MARK: 对界面的发布

    /// 已导入的备份包（按导入时间倒序）。
    @Published private(set) var packages: [ImportedPackage] = []
    /// 当前激活的备份包 id。
    @Published private(set) var activePackageID: String? {
        didSet { if oldValue != activePackageID { persistIndex() } }
    }
    /// 激活包的库快照（只读）。
    @Published private(set) var activePayload: LibraryPayload?
    /// 激活包的扩展字段视图（分包商/隐患关联；现状包为空视图）。
    @Published private(set) var activeExtended: ExtendedSnapshot = ExtendedSnapshot()
    /// 激活包的库加载阶段。
    @Published private(set) var payloadPhase: PayloadPhase = .empty
    /// 导入流程阶段。
    @Published var importPhase: ImportPhase = .idle
    /// 导入过程的即时提示（密码不对、钥匙串写入失败等），弹窗内展示。
    @Published private(set) var lastImportError: String?

    /// 当前激活包的登记条目（标题栏 / 侧栏用）。
    var activePackage: ImportedPackage? {
        packages.first { $0.id == activePackageID }
    }

    /// 激活包的主密钥（内存持有，不落盘；预览解密与验真比对用）。
    private(set) var activeMasterKey: Data?

    // MARK: 私有状态

    /// 密码弹窗正在为哪个文件夹导入（awaitingPassword 阶段持有）。
    private var pendingImportFolder: URL?
    private var pendingPreview: PackagePreview?

    /// 激活包密钥的钥匙串 service（与 App 侧主密钥条目分开，互不可见）。
    private static let keychainService = "com.nq9831.ConstructionSafetyCamera.MacStation"

    // MARK: 生命周期

    init() {
        loadIndex()
    }

    /// 首次进入界面时调用：把激活包的库在后台解码出来。
    func bootstrap() {
        guard activePayload == nil, activePackageID != nil else { return }
        reloadActivePayload()
    }

    // MARK: - 导入流程

    /// 第一步：选择备份包文件夹 → 读清单 → 出预览（或直接失败）。
    func beginImport(from url: URL) {
        guard case .idle = importPhase else { return }
        importPhase = .validating
        Task {
            do {
                let validated = try PackageIO.validateBackupFolder(url)
                let preview = try PackageIO.preview(from: validated)
                // 指纹去重：同一包重复导入只会造成并存副本，没有价值。
                let fingerprint = PackageIO.fingerprint(of: preview.manifest)
                if let existing = packages.first(where: {
                    PackageIO.fingerprint(of: self.summary(of: $0)) == fingerprint
                }) {
                    importPhase = .failed("该备份包已导入过（\(existing.displayName)），已在列表中。")
                    return
                }
                pendingImportFolder = validated
                pendingPreview = preview
                importPhase = .awaitingPassword(preview)
            } catch let error as PackageImportError {
                importPhase = .failed(error.errorDescription ?? "\(error)")
            } catch {
                importPhase = .failed("读取备份包失败：\(error.localizedDescription)")
            }
        }
    }

    /// 第二步：用户提交密码 → 解封装 → 解密快照 → 复制到本地 → 入索引。
    func confirmImport(password: String) {
        guard case .awaitingPassword = importPhase,
              let folder = pendingImportFolder,
              let preview = pendingPreview else { return }
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // 空密码：留在弹窗（密码框自己会提示），不进入导入。
            return
        }
        importPhase = .importing(progress: 0, completedBytes: 0, totalBytes: preview.manifest.totalBytes)
        Task {
            await performImport(folder: folder, password: trimmed, preview: preview)
        }
    }

    /// 导入主体（后台）。每一步失败都把 `importPhase` 置为明确的失败原因；
    /// 密码不对时退回密码弹窗（保留已读预览），让用户直接重试。
    private func performImport(folder: URL, password: String, preview: PackagePreview) async {
        do {
            // 1. 解出主密钥（PBKDF2 是秒级 CPU，跑在后台）。
            let masterKey: Data
            do {
                masterKey = try await Self.run {
                    try PackageIO.masterKey(from: folder, password: password)
                }
            } catch PackageImportError.wrongPassword {
                lastImportError = "备份密码不正确，请重试"
                importPhase = .awaitingPassword(preview)
                return
            }

            // 2. 解密库快照并解码（大 JSON，后台）；同一次解密顺带摘扩展字段。
            let snapshot = try await Self.run {
                try PackageIO.loadSnapshot(from: folder, masterKey: masterKey)
            }
            let payload = snapshot.payload

            // 3. 复制整包到本地存储区（字节级进度，后台线程回调）。
            let packageID = UUID().uuidString
            let destination = PackagePaths.packageDirectory(id: packageID)
            let throttle = PublishThrottle()
            let copiedBytes = try await Self.copyInBackground(from: folder, to: destination) { completed, total in
                guard throttle.shouldPublish() else { return }
                Task { @MainActor [weak self] in
                    self?.importPhase = .importing(
                        progress: total > 0 ? Double(completed) / Double(total) : 0,
                        completedBytes: completed,
                        totalBytes: total
                    )
                }
            }

            // 4. 主密钥入本机钥匙串（ThisDeviceOnly）。失败不阻断导入，只如实报告。
            var keychainNotice: String?
            do {
                try KeychainKeyStore(
                    service: Self.keychainService,
                    account: "master-key-\(packageID)"
                ).store(masterKey)
            } catch {
                keychainNotice = "主密钥未能存入钥匙串（\(error.localizedDescription)），重启管理台后需要重新输密码解锁。"
            }

            // 5. 入索引、置为激活、快照已在内存——直接就绪。
            let entry = ImportedPackage(
                id: packageID,
                importedAt: .now,
                manifestCreatedAt: preview.manifest.createdAt,
                deviceName: preview.manifest.deviceName,
                appVersion: preview.manifest.appVersion,
                recordCount: preview.manifest.recordCount,
                fileCount: preview.manifest.fileCount,
                totalBytes: copiedBytes,
                sourceFolderName: folder.lastPathComponent
            )
            packages.insert(entry, at: 0)
            activeMasterKey = masterKey
            activePayload = payload
            activeExtended = snapshot.extended
            payloadPhase = .ready
            activePackageID = packageID
            persistIndex()
            importPhase = keychainNotice.map { .failed($0) } ?? .succeeded
            pendingImportFolder = nil
            pendingPreview = nil
            lastImportError = nil
        } catch let error as PackageImportError {
            importPhase = .failed(error.errorDescription ?? "\(error)")
        } catch {
            importPhase = .failed("导入失败：\(error.localizedDescription)")
        }
    }

    /// 取消当前导入流程（关掉弹窗时调用）。
    func cancelImport() {
        guard case .awaitingPassword = importPhase else { return }
        importPhase = .idle
        pendingImportFolder = nil
        pendingPreview = nil
        lastImportError = nil
    }

    /// 失败/成功后的复位（界面上「完成」「知道了」按钮）。
    func dismissImportResult() {
        importPhase = .idle
        pendingImportFolder = nil
        pendingPreview = nil
        lastImportError = nil
    }

    // MARK: - 切换与解锁

    /// 切换激活的备份包。
    func switchActive(to id: String) {
        guard id != activePackageID else { return }
        activePackageID = id
        activePayload = nil
        activeMasterKey = nil
        activeExtended = ExtendedSnapshot()
        reloadActivePayload()
    }

    /// 重新加载激活包的库快照（后台解码）。
    func reloadActivePayload() {
        guard let package = activePackage else {
            payloadPhase = .empty
            return
        }
        payloadPhase = .loading
        let keyStore = KeychainKeyStore(
            service: Self.keychainService,
            account: "master-key-\(package.id)"
        )
        guard let masterKey = try? keyStore.loadKey(), masterKey.count == FileCrypto.keyByteCount else {
            payloadPhase = .locked
            return
        }
        Task {
            do {
                let snapshot = try await Self.run {
                    try PackageIO.loadSnapshot(from: package.localDirectory, masterKey: masterKey)
                }
                // 用户可能在中途切换了包：加载完成时校验还是当前激活包，不是就丢弃。
                guard activePackageID == package.id else { return }
                activeMasterKey = masterKey
                activePayload = snapshot.payload
                activeExtended = snapshot.extended
                payloadPhase = .ready
            } catch let error as PackageImportError {
                guard activePackageID == package.id else { return }
                payloadPhase = .failed(error.errorDescription ?? "\(error)")
            } catch {
                guard activePackageID == package.id else { return }
                payloadPhase = .failed("库快照加载失败：\(error.localizedDescription)")
            }
        }
    }

    /// 钥匙串丢了主密钥时用密码重新解锁（从本地副本的 key.wrap 解）。
    func unlockActive(password: String) {
        guard let package = activePackage else { return }
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        payloadPhase = .loading
        Task {
            do {
                let masterKey = try await Self.run {
                    try PackageIO.masterKey(from: package.localDirectory, password: trimmed)
                }
                let snapshot = try await Self.run {
                    try PackageIO.loadSnapshot(from: package.localDirectory, masterKey: masterKey)
                }
                try? KeychainKeyStore(
                    service: Self.keychainService,
                    account: "master-key-\(package.id)"
                ).store(masterKey)
                guard activePackageID == package.id else { return }
                activeMasterKey = masterKey
                activePayload = snapshot.payload
                activeExtended = snapshot.extended
                payloadPhase = .ready
            } catch let error as PackageImportError {
                payloadPhase = .failed(error.errorDescription ?? "\(error)")
            } catch {
                payloadPhase = .failed("解锁失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 移除

    /// 移除备份包：删本地副本与钥匙串条目。用户手里的原始备份包不受影响。
    func removePackage(id: String) {
        packages.removeAll { $0.id == id }
        try? KeychainKeyStore(
            service: Self.keychainService,
            account: "master-key-\(id)"
        ).delete()
        try? FileManager.default.removeItem(at: PackagePaths.packageDirectory(id: id))
        if activePackageID == id {
            activePayload = nil
            activeMasterKey = nil
            activeExtended = ExtendedSnapshot()
            // 有别的包就切到最新的，否则空态。
            activePackageID = packages.first?.id
            reloadActivePayload()
        }
        persistIndex()
    }

    // MARK: - 索引持久化

    private func loadIndex() {
        do {
            let data = try Data(contentsOf: PackagePaths.indexFile)
            let index = try JSONDecoder().decode(PackageIndex.self, from: data)
            // 本地副本被手工删掉的条目自动清掉（保持列表与磁盘一致）。
            packages = index.packages.filter {
                FileManager.default.fileExists(
                    atPath: $0.localDirectory.appendingPathComponent("manifest.json").path
                )
            }
            activePackageID = index.activeID.flatMap { id in
                packages.first { $0.id == id }?.id
            } ?? packages.first?.id
        } catch {
            // 没有索引（首次启动）按空库处理，不报错。
            packages = []
            activePackageID = nil
        }
    }

    private func persistIndex() {
        let index = PackageIndex(packages: packages, activeID: activePackageID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(index)
            try FileManager.default.createDirectory(at: PackagePaths.root, withIntermediateDirectories: true)
            try data.write(to: PackagePaths.indexFile, options: .atomic)
        } catch {
            // 索引写失败是环境异常（磁盘满/权限）；下次导入会重写，这里如实打日志。
            print("[MacStation] 索引写入失败：\(error)")
        }
    }

    // MARK: - 工具

    /// 从登记条目还原清单摘要（指纹比对用）。
    private func summary(of package: ImportedPackage) -> PackageManifestSummary {
        PackageManifestSummary(
            createdAt: package.manifestCreatedAt,
            deviceName: package.deviceName,
            appVersion: package.appVersion,
            recordCount: package.recordCount,
            fileCount: package.fileCount,
            totalBytes: package.totalBytes
        )
    }

    // MARK: - 后台执行器

    private nonisolated static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try work()
        }.value
    }

    private nonisolated static func copyInBackground(
        from source: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> Int64 {
        try await Task.detached(priority: .userInitiated) {
            try PackageIO.copyPackage(from: source, to: destination, onProgress: onProgress)
        }.value
    }
}
