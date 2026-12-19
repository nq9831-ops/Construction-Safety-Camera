import CSCore
import Foundation
import SwiftData
import UIKit

// MARK: - 云备份总控

/// 云备份的状态与编排中心（主线程单例）。
///
/// 为什么是单例而不是环境对象：备份需要横跨三个互不相邻的调用点——
/// 设置页界面、拍摄入库后的自动触发（通知）、恢复流程——而根视图装配
/// （`ConstructionSafetyCameraApp`）不在本期改动范围内，注入不了
/// `environmentObject`。单例让三处天然共享同一份状态；对 `AppEnvironment`
/// 的依赖通过按需访问 `AppEnvironment.shared` 获得，避免单例初始化顺序问题。
///
/// 线程纪律（对应产品要求）：
/// - 所有 `@Published` 状态只在主线程更新；进度发布带节流（≥120ms 或阶段切换
///   才真正写 `@Published`），文件 IO 与加解密全部在后台执行器
///   （`nonisolated static async` 函数 / provider 的异步方法）上完成；
/// - SwiftData 的读写只发生在 `AppEnvironment.shared.context`（主上下文），
///   主线程只摘**纯值**（DTO 快照、路径字符串）交给后台，模型对象从不过界。
@MainActor
final class CloudBackupStore: ObservableObject {

    static let shared = CloudBackupStore()

    // MARK: 状态模型

    /// 任务阶段。取消在界面上按「失败」如实呈现（错误文案写明已取消）。
    enum Phase: Equatable {
        case idle, preparing, backingUp, restoring, completed, failed
    }

    /// 进度快照：阶段、当前文件、计数、字节、百分比、起始时间。
    struct ProgressSnapshot: Equatable {
        var phase: Phase = .idle
        var currentFile: String?
        var completedCount: Int = 0
        var totalCount: Int = 0
        var transferredBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var startedAt: Date?

        /// 总体百分比（0…1）。总字节未知时按 0 处理，完成后置满。
        var fraction: Double {
            guard totalBytes > 0 else { return phase == .completed ? 1 : 0 }
            return min(1, Double(transferredBytes) / Double(totalBytes))
        }
    }

    /// 恢复前的摘要（给用户确认「这包是哪台设备、多大、多少条」）。
    struct RestorePreview: Equatable {
        let createdAt: Date
        let deviceName: String
        let appVersion: String
        let recordCount: Int
        let fileCount: Int
        let totalBytes: Int64
        let hasKeyWrap: Bool

        fileprivate init(manifest: BackupManifest, hasKeyWrap: Bool) {
            self.createdAt = manifest.createdAt
            self.deviceName = manifest.deviceName
            self.appVersion = manifest.appVersion
            self.recordCount = manifest.recordCount
            self.fileCount = manifest.files.count
            self.totalBytes = manifest.totalByteCount
            self.hasKeyWrap = hasKeyWrap
        }
    }

    /// 恢复结果（如实展示：插入了多少、跳过多少、冲突与校验失败各是哪些）。
    struct RestoreSummary: Equatable {
        var insertedRecords: Int
        var skippedIdentical: Int
        var recordConflicts: [String]
        var filesRestored: Int
        var filesRewrapped: Int
        var filesVerified: Int
        var conflictsKeptLocal: [String]
        var verificationFailures: [FileVerificationFailure]
        var thumbnailsRebuilt: Int
    }

    // MARK: 对界面的发布

    @Published private(set) var progress = ProgressSnapshot()
    @Published private(set) var isConnected = false
    @Published private(set) var hasBackupPassword = false
    @Published private(set) var lastBackupAt: Date?
    @Published private(set) var lastRestoreAt: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var restorePreview: RestorePreview?
    @Published private(set) var lastRestoreSummary: RestoreSummary?
    /// 恢复流程内的即时提示（密码不对、读取失败等），恢复弹层展示。
    @Published private(set) var restoreMessage: String?
    /// 备份密码弹层的即时提示（设置成功 / 校验失败）。
    @Published var passwordMessage: String?
    /// 自动备份开关（持久化）。
    @Published var autoBackupEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoBackupEnabled, forKey: Self.autoEnabledKey)
            if oldValue != autoBackupEnabled {
                AutoBackupScheduler.shared.refreshSchedule()
            }
        }
    }

    /// 是否有任务在跑（界面据此禁用操作行、显示进度条）。
    var isRunning: Bool {
        switch progress.phase {
        case .preparing, .backingUp, .restoring: return true
        default: return false
        }
    }

    /// 已连接文件夹的展示名。
    var connectedFolderName: String? { provider.connectedFolderName }

    /// 自动备份当前能不能用（开关打开的前置条件）。
    var canAutoBackup: Bool { isConnected && hasBackupPassword }

    /// 当前备份健康度（纯逻辑在 CSCore `BackupHealth`，这里只注入本机状态）。
    func healthReport(at now: Date = Date(), calendar: Calendar = .current) -> BackupHealthReport {
        BackupHealth.evaluate(
            BackupHealthInput(
                lastSuccessAt: lastBackupAt,
                lastError: lastError,
                autoBackupEnabled: autoBackupEnabled,
                isConnected: isConnected,
                hasBackupPassword: hasBackupPassword,
                now: now
            ),
            calendar: calendar
        )
    }

    // MARK: 私有状态

    private let provider = FilesFolderProvider()
    private var task: Task<Void, Never>?
    private var autoTask: Task<Void, Never>?
    /// 自动备份被「上一轮还在跑」挡下时的待办标记，跑完立即补排。
    private var pendingAuto = false

    /// 进度的工作副本（每步实时更新），`progress` 是它节流后的对外投影。
    private var live = ProgressSnapshot()
    private var lastPublishAt = Date.distantPast
    private var stagedSnapshot: ProgressSnapshot?
    private var flushTask: Task<Void, Never>?
    /// 当前正在传输文件的「累计基准」，配合单调保护防止乱序回调让百分比回跳。
    private var activeFileBase: Int64 = -1

    // MARK: 持久化键

    private static let autoEnabledKey = "csc.backup.auto"
    private static let lastBackupAtKey = "csc.backup.lastBackupAt"
    private static let lastRestoreAtKey = "csc.backup.lastRestoreAt"
    private static let lastErrorKey = "csc.backup.lastError"
    /// 备份密码的封装密钥（KEK）在 Keychain 的账户名。
    /// KEK 是密码的派生物，不等于密码：明文密码绝不落盘、绝不写日志；
    /// KEK 放 Keychain（ThisDeviceOnly）让自动备份无需用户重输密码。
    private static let wrapKeyAccount = "backup-wrap-key"
    private static let wrapSaltKey = "csc.backup.wrapSalt"
    private static let wrapIterationsKey = "csc.backup.wrapIterations"

    private var wrapKeyStore: KeychainKeyStore {
        KeychainKeyStore(account: Self.wrapKeyAccount)
    }

    private var storedIterations: Int {
        UserDefaults.standard.object(forKey: Self.wrapIterationsKey) as? Int
            ?? BackupKeyWrapper.defaultIterations
    }

    // MARK: - 生命周期

    private init() {
        let defaults = UserDefaults.standard
        autoBackupEnabled = defaults.bool(forKey: Self.autoEnabledKey)
        if defaults.object(forKey: Self.lastBackupAtKey) != nil {
            lastBackupAt = Date(timeIntervalSince1970: defaults.double(forKey: Self.lastBackupAtKey))
        }
        if defaults.object(forKey: Self.lastRestoreAtKey) != nil {
            lastRestoreAt = Date(timeIntervalSince1970: defaults.double(forKey: Self.lastRestoreAtKey))
        }
        lastError = defaults.string(forKey: Self.lastErrorKey)
        hasBackupPassword = (try? wrapKeyStore.loadKey()) != nil

        // 新拍摄内容入库的通知（AppEnvironment 的 CaptureIngest 发出）→ 自动备份。
        NotificationCenter.default.addObserver(
            forName: .captureStored, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleCaptureStored()
            }
        }
    }

    // MARK: - 连接管理

    /// 连接备份文件夹（文档选择器回调）。
    func connectFolder(_ url: URL) {
        do {
            try provider.connect(to: url)
            isConnected = provider.isConnected
            lastError = nil
            persistStatus()
            AutoBackupScheduler.shared.refreshSchedule()
        } catch {
            isConnected = provider.isConnected
            lastError = "连接备份文件夹失败：\(error.localizedDescription)"
            persistStatus()
        }
    }

    /// 断开连接。云端已有备份包保留，只是 App 不再自动读写它。
    func disconnectFolder() {
        provider.disconnect()
        isConnected = false
        if autoBackupEnabled {
            autoBackupEnabled = false
        }
        AutoBackupScheduler.shared.refreshSchedule()
    }

    // MARK: - 备份密码

    /// 设置 / 修改备份密码。
    ///
    /// 存的是 PBKDF2 派生出的封装密钥（KEK，Keychain ThisDeviceOnly），
    /// 不是密码本身；盐与迭代次数存 UserDefaults（非机密，且随 KDF 参数演进）。
    /// 修改密码后若已连接文件夹，立即重写远端 key.wrap——否则「改完密码还没备份」
    /// 的窗口期内，远端封装仍指向旧密码，新手机上会解不开。
    @discardableResult
    func setBackupPassword(oldPassword: String?, newPassword: String) -> Bool {
        let trimmed = newPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else {
            passwordMessage = "备份密码至少 4 位"
            return false
        }
        if hasBackupPassword {
            // 修改密码必须先验旧密码：派生结果与 Keychain 里的 KEK 逐字节比对。
            guard let oldPassword, !oldPassword.isEmpty,
                  let salt = UserDefaults.standard.data(forKey: Self.wrapSaltKey),
                  let current = try? wrapKeyStore.loadKey(),
                  let derivedOld = try? BackupKeyWrapper.deriveWrapKey(
                      password: oldPassword, salt: salt, iterations: storedIterations
                  ), derivedOld == current else {
                passwordMessage = "当前密码不正确"
                return false
            }
        }
        do {
            let salt = BackupKeyWrapper.randomSalt()
            let kek = try BackupKeyWrapper.deriveWrapKey(
                password: trimmed, salt: salt, iterations: BackupKeyWrapper.defaultIterations
            )
            try wrapKeyStore.store(kek)
            UserDefaults.standard.set(salt, forKey: Self.wrapSaltKey)
            UserDefaults.standard.set(BackupKeyWrapper.defaultIterations, forKey: Self.wrapIterationsKey)
            let wasSetting = !hasBackupPassword
            hasBackupPassword = true
            passwordMessage = wasSetting ? "备份密码已设置" : "备份密码已修改，云端封装会随之重写"
            if provider.isConnected {
                Task { await self.rewriteKeyWrap() }
            }
            AutoBackupScheduler.shared.refreshSchedule()
            return true
        } catch {
            passwordMessage = "设置失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 立即用本机 KEK 重写远端 key.wrap（小文件，静默完成；失败如实记错误）。
    private func rewriteKeyWrap() async {
        guard provider.isConnected,
              let (kek, salt, iterations) = currentWrapKey(),
              let masterKey = loadMasterKey() else { return }
        do {
            let envelope = try BackupKeyWrapper.wrap(
                masterKey: masterKey, wrapKey: kek, salt: salt, iterations: iterations
            )
            try await provider.upload(data: try envelope.encoded(), to: "key.wrap", onProgress: nil)
        } catch {
            lastError = "更新云端密钥封装失败：\(error.localizedDescription)"
            persistStatus()
        }
    }

    private func currentWrapKey() -> (kek: Data, salt: Data, iterations: Int)? {
        guard let kek = try? wrapKeyStore.loadKey(),
              let salt = UserDefaults.standard.data(forKey: Self.wrapSaltKey) else { return nil }
        return (kek, salt, storedIterations)
    }

    private func loadMasterKey() -> Data? {
        guard let key = try? KeychainKeyStore().loadKey(),
              key.count == FileCrypto.keyByteCount else { return nil }
        return key
    }

    // MARK: - 自动备份

    /// 新拍摄内容入库（`Notification.captureStored`）后调用。
    /// 前置条件不满足时安静退出——自动备份不该在现场弹错误打扰拍摄，
    /// 状态问题留给设置页如实展示。
    private func handleCaptureStored() {
        // 证据链即时续链：不等备份/导出时的惰性同步；失败不打断拍摄（校验时会如实报告）。
        _ = try? EvidenceChainService(store: env.store).sync(in: env.context)
        guard autoBackupEnabled, canAutoBackup else { return }
        if isRunning {
            pendingAuto = true
            return
        }
        autoTask?.cancel()
        autoTask = Task { [weak self] in
            // 去抖：连拍多张只触发一轮备份，也给 context.save() 留出落库时间。
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.performBackup(isAutomatic: true)
        }
    }

    /// 手动立即备份。
    func backupNow() {
        guard !isRunning else { return }
        task = Task { await performBackup(isAutomatic: false) }
    }

    /// 取消当前备份 / 恢复。已上传的文件不做清理：清单没重写，它们只是冗余字节。
    func cancel() {
        task?.cancel()
    }

    /// 后台任务（BGProcessingTask）触发的自动增量备份：复用同一套备份编排与进度状态。
    ///
    /// 与前台自动备份的区别只在入口：不做 3 秒去抖，由系统在充电+锁屏时调度。
    /// 返回本轮是否成功完成（前置条件不满足 / 被取消 / 失败均返回 false）。
    func performBackgroundBackup() async -> Bool {
        guard !isRunning else { return false }
        guard autoBackupEnabled, canAutoBackup else { return false }
        await performBackup(isAutomatic: true)
        return progress.phase == .completed
    }

    // MARK: - 备份编排

    private func performBackup(isAutomatic: Bool) async {
        defer { AutoBackupScheduler.shared.refreshSchedule() }
        guard !isRunning else { pendingAuto = true; return }
        guard provider.isConnected else {
            setPhase(.failed, error: "未连接备份文件夹，本轮\(isAutomatic ? "自动" : "")备份跳过")
            return
        }
        guard hasBackupPassword, let (kek, salt, iterations) = currentWrapKey() else {
            setPhase(.failed, error: "未设置备份密码，本轮备份跳过")
            return
        }
        guard let masterKey = loadMasterKey() else {
            setPhase(.failed, error: "主密钥不可用，无法备份")
            return
        }

        live = ProgressSnapshot(phase: .preparing, startedAt: Date())
        publishSnapshot(force: true)

        do {
            // 1. 主线程：导出库快照与文件清单。SwiftData 必须在主上下文读，
            //    导出结果是纯值 DTO，之后的后台阶段不再触碰模型对象。
            let payload = try LibrarySerializer.exportPayload(in: env.context)
            let relPaths = LibrarySerializer.backedUpRelPaths(in: env.context)
            let payloadData = try payload.encoded()

            // 2. 后台：快照加密 + 本机文件清点（读字节、算哈希）。
            let libraryCipher = try await Self.encryptInBackground(payloadData, masterKey: masterKey)
            let scan = await Self.scanLocalFiles(relPaths: relPaths, store: env.store) { [weak self] done, total, bytes in
                Task { @MainActor [weak self] in
                    self?.updateProgress {
                        $0.completedCount = done
                        $0.totalCount = total
                        $0.transferredBytes = bytes
                    }
                }
            }

            // 3. 远端现有清单 → 增量计划（远端没有清单按空目录处理，全量上传）。
            var remoteManifest: BackupManifest?
            if let data = try? await provider.download(from: Self.manifestPath, onProgress: nil) {
                remoteManifest = try? BackupManifest.decode(from: data)
            }
            let plan = BackupPlanner.planUpload(local: scan.entries, remote: remoteManifest)

            // 4. 备份中：上传缺失/变更的媒体文件。
            live.phase = .backingUp
            live.completedCount = 0
            live.totalCount = plan.filesToUpload.count + 3   // 媒体文件 + key.wrap + library.enc + manifest
            live.transferredBytes = 0
            live.totalBytes = plan.totalByteCount
                + Int64(libraryCipher.count) + 4096          // 4KB：key.wrap 与 manifest 的估算体积
            publishSnapshot(force: true)

            var completed = 0
            var transferred: Int64 = 0
            for entry in plan.filesToUpload {
                try Task.checkCancellation()
                let cipher = try await Self.readFile(relPath: entry.path, store: env.store)
                updateProgress { $0.currentFile = entry.path }
                let base = transferred
                let size = Int64(entry.byteCount)
                activeFileBase = base
                try await provider.upload(data: cipher, to: "files/" + entry.path) { [weak self] fraction in
                    let withinFile = Int64(Double(size) * min(max(fraction, 0), 1))
                    Task { @MainActor [weak self] in
                        self?.bumpFileProgress(base: base, withinFile: withinFile)
                    }
                }
                completed += 1
                transferred += size
                activeFileBase = -1
                updateProgress {
                    $0.completedCount = completed
                    $0.transferredBytes = transferred
                }
            }

            // 5. key.wrap：用本机 KEK 重写（主密钥轮换后自动跟随）。
            updateProgress { $0.currentFile = Self.keyWrapPath }
            let envelope = try BackupKeyWrapper.wrap(
                masterKey: masterKey, wrapKey: kek, salt: salt, iterations: iterations
            )
            let envelopeData = try envelope.encoded()
            try await provider.upload(data: envelopeData, to: Self.keyWrapPath, onProgress: nil)
            completed += 1
            transferred += Int64(envelopeData.count)
            updateProgress { $0.completedCount = completed; $0.transferredBytes = transferred }

            // 6. library.enc。
            updateProgress { $0.currentFile = Self.libraryPath }
            try await provider.upload(data: libraryCipher, to: Self.libraryPath) { [weak self] fraction in
                let withinFile = Int64(Double(libraryCipher.count) * min(max(fraction, 0), 1))
                Task { @MainActor [weak self] in
                    self?.bumpFileProgress(base: transferred, withinFile: withinFile)
                }
            }
            completed += 1
            transferred += Int64(libraryCipher.count)
            updateProgress { $0.completedCount = completed; $0.transferredBytes = transferred }

            // 7. manifest.json：每轮结束重写（增量语义的锚点）。
            updateProgress { $0.currentFile = Self.manifestPath }
            let manifest = BackupManifest(
                createdAt: Date(),
                deviceName: UIDevice.current.name,
                appVersion: Self.appVersionText(),
                recordCount: payload.recordCount,
                files: scan.entries,
                evidenceChain: EvidenceChainService(store: env.store).syncSummary(in: env.context)
            )
            try await provider.upload(data: try manifest.encoded(), to: Self.manifestPath, onProgress: nil)
            completed += 1
            updateProgress {
                $0.completedCount = completed
                $0.currentFile = nil
                $0.transferredBytes = $0.totalBytes
                $0.phase = .completed
            }
            publishSnapshot(force: true)

            // 8. 收尾：读不到的文件如实记警告（它们没有备份），其余情况清空旧错误。
            lastBackupAt = Date()
            lastError = scan.unreadablePaths.isEmpty
                ? nil
                : "有 \(scan.unreadablePaths.count) 个文件读取失败，未纳入本轮备份"
            persistStatus()
            if pendingAuto {
                pendingAuto = false
                handleCaptureStored()
            }
        } catch is CancellationError {
            setPhase(.failed, error: "备份已取消")
        } catch {
            setPhase(.failed, error: "备份失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 恢复编排

    /// 预览备份包：读清单与 key.wrap 存在性，产出摘要供用户确认。
    /// 用一次性书签连接所选文件夹（不影响已连接的备份位置）。
    func previewRestore(from url: URL) async {
        do {
            let temporary = FilesFolderProvider()
            try temporary.connect(to: url)
            let manifestData = try await temporary.download(from: Self.manifestPath, onProgress: nil)
            let manifest = try BackupManifest.decode(from: manifestData)
            let hasKeyWrap = (try? await temporary.download(from: Self.keyWrapPath, onProgress: nil)) != nil
            restoreProvider = temporary
            restorePreview = RestorePreview(manifest: manifest, hasKeyWrap: hasKeyWrap)
            restoreMessage = nil
        } catch {
            restoreProvider = nil
            restorePreview = nil
            restoreMessage = "读取备份包失败：\(error.localizedDescription)"
        }
    }

    /// 执行恢复：密码解封 → 逐文件下载/校验/按本机密钥落盘 → 按 id 合并库 → 重建缩略图。
    ///
    /// 顺序刻意安排：密码校验最先（错了不动任何本机数据），文件其次，
    /// 库合并最后——中途取消最多留下若干文件，重跑一遍即可幂等补齐。
    func performRestore(password: String) async {
        guard !isRunning else { return }
        guard let provider = restoreProvider, restorePreview != nil else {
            restoreMessage = "请先选择备份文件夹"
            return
        }
        guard let localKey = loadMasterKey() else {
            restoreMessage = "本机主密钥不可用，无法恢复"
            return
        }
        live = ProgressSnapshot(phase: .preparing, startedAt: Date())
        publishSnapshot(force: true)

        do {
            // 1. 清单 + 解封（密码错误在这里就暴露，且不写任何本机文件）。
            let manifestData = try await provider.download(from: Self.manifestPath, onProgress: nil)
            let manifest = try BackupManifest.decode(from: manifestData)
            let envelopeData = try await provider.download(from: Self.keyWrapPath, onProgress: nil)
            let envelope = try KeyWrapEnvelope.decode(from: envelopeData)
            let sourceKey = try await Self.unwrapInBackground(envelope, password: password)
            let sourceCrypto = try FileCrypto(keyData: sourceKey)
            let localCrypto = try FileCrypto(keyData: localKey)
            // 关键分支：备份的密钥与本机不同时，所有落地文件都走「Ks 解密 → Kt 重加密」。
            let keysDiffer = localKey != sourceKey

            // 2. 主线程：本机被记录占用的路径（合并前取，恢复出来的不算）。
            let ownedPaths = LibrarySerializer.referencedRelPaths(in: env.context)

            // 3. 逐文件：下载 → 哈希校验 → 决策 → 落盘。
            live.phase = .restoring
            live.completedCount = 0
            live.totalCount = manifest.files.count
            live.transferredBytes = 0
            live.totalBytes = manifest.totalByteCount
            publishSnapshot(force: true)

            var completed = 0
            var transferred: Int64 = 0
            var filesRestored = 0
            var filesRewrapped = 0
            var filesVerified = 0
            var conflictsKeptLocal: [String] = []
            var failures: [FileVerificationFailure] = []

            for entry in manifest.files {
                try Task.checkCancellation()
                updateProgress { $0.currentFile = entry.path }
                let localData = try? env.store.read(relPath: entry.path)
                let localMatches = localData.map { BackupHashing.sha256Hex(of: $0) == entry.sha256 } ?? false
                let base = transferred
                let size = Int64(entry.byteCount)
                activeFileBase = base
                let downloaded: Data?
                if localMatches {
                    downloaded = nil
                } else {
                    downloaded = try await provider.download(from: "files/" + entry.path) { [weak self] fraction in
                        let withinFile = Int64(Double(size) * min(max(fraction, 0), 1))
                        Task { @MainActor [weak self] in
                            self?.bumpFileProgress(base: base, withinFile: withinFile)
                        }
                    }
                }
                let decision = RestoreFileResolver.resolve(
                    entry: entry,
                    localData: localData,
                    downloadedData: downloaded,
                    localPathIsOwned: ownedPaths.contains(entry.path),
                    keysDiffer: keysDiffer,
                    sourceCrypto: sourceCrypto,
                    targetCrypto: localCrypto
                )
                switch decision {
                case .alreadySynchronized:
                    filesVerified += 1
                case .rewrapInPlace(let cipher):
                    try env.store.write(cipher, to: entry.path)
                    filesRewrapped += 1
                case .writeRestored(let cipher):
                    try env.store.write(cipher, to: entry.path)
                    filesRestored += 1
                case .conflictKeptLocal:
                    conflictsKeptLocal.append(entry.path)
                case .verificationFailed(let expected, let actual):
                    failures.append(
                        FileVerificationFailure(path: entry.path, expectedSHA256: expected, actualSHA256: actual)
                    )
                }
                completed += 1
                transferred += size
                activeFileBase = -1
                updateProgress {
                    $0.completedCount = completed
                    $0.transferredBytes = transferred
                }
            }

            // 4. 库合并：解密快照 → 按 id 非破坏性导入 → 落库。
            updateProgress { $0.currentFile = Self.libraryPath }
            let libraryCipher = try await provider.download(from: Self.libraryPath, onProgress: nil)
            let payloadPlain = try await Self.decryptInBackground(libraryCipher, masterKey: sourceKey)
            let payload = try LibraryPayload.decode(from: payloadPlain)
            let merge = try LibrarySerializer.importPayload(payload, into: env.context)
            env.save()

            // 4.1 证据链：新设备恢复时用备份 manifest 的链摘要重建本机链状态；
            // 本机已有链状态时不覆盖（保留本机既有链，避免把增量段回退掉）。
            // 重建失败只提示、不阻断恢复——照片与业务数据已经安全落库。
            var chainRestoreWarning: String?
            if let chainSummary = manifest.evidenceChain {
                let chainService = EvidenceChainService(store: env.store)
                if chainService.currentSummary() == nil {
                    do {
                        _ = try chainService.restore(from: chainSummary, in: env.context)
                    } catch {
                        chainRestoreWarning = "证据链状态未能按备份重建：\(error.localizedDescription)"
                    }
                }
            }

            // 5. 缩略图重建（照片在 CSCore，视频在本层 AVFoundation；失败不阻断）。
            let tasks = ThumbnailRebuildTask.tasks(from: payload.photos)
            let photoThumbs = await Self.rebuildPhotoThumbnails(
                tasks, store: env.store, masterKey: localKey, thumbRoot: env.thumbRoot
            )
            var videoThumbs = 0
            for videoTask in tasks where videoTask.isVideo {
                if await VideoThumbBackfiller.rebuild(
                    task: videoTask, store: env.store, masterKey: localKey, thumbRoot: env.thumbRoot
                ) {
                    videoThumbs += 1
                }
            }

            updateProgress {
                $0.completedCount = $0.totalCount
                $0.currentFile = nil
                $0.transferredBytes = $0.totalBytes
                $0.phase = .completed
            }
            publishSnapshot(force: true)
            lastRestoreAt = Date()
            lastRestoreSummary = RestoreSummary(
                insertedRecords: merge.totalInserted,
                skippedIdentical: merge.skippedIdentical,
                recordConflicts: merge.conflictsKeptLocal,
                filesRestored: filesRestored,
                filesRewrapped: filesRewrapped,
                filesVerified: filesVerified,
                conflictsKeptLocal: conflictsKeptLocal,
                verificationFailures: failures,
                thumbnailsRebuilt: photoThumbs + videoThumbs
            )
            lastError = failures.isEmpty
                ? nil
                : "恢复时有 \(failures.count) 个文件校验失败，明细见恢复结果"
            persistStatus()
            restoreMessage = failures.isEmpty
                ? chainRestoreWarning
                : "有 \(failures.count) 个文件与清单哈希不符，未恢复"
        } catch BackupKeyError.wrongPassword {
            updateProgress { $0.phase = .failed; $0.currentFile = nil }
            publishSnapshot(force: true)
            restoreMessage = "备份密码不正确"
        } catch is CancellationError {
            setPhase(.failed, error: "恢复已取消")
            restoreMessage = "恢复已取消"
        } catch {
            setPhase(.failed, error: "恢复失败：\(error.localizedDescription)")
            restoreMessage = "恢复失败：\(error.localizedDescription)"
        }
    }

    /// 清空恢复流程的临时状态（关闭恢复弹层时调用）。
    func clearRestoreSession() {
        restorePreview = nil
        restoreProvider = nil
        restoreMessage = nil
    }

    /// 恢复弹层用的一次性 provider（选择文件夹后持有，执行阶段复用）。
    private var restoreProvider: FilesFolderProvider?

    // MARK: - 进度发布（节流）

    /// 实时推进工作副本；`progress` 只在 ≥120ms 间隔或强制（阶段切换）时更新，
    /// 避免分块回调每秒上百次地刷新界面。
    private func updateProgress(_ mutate: (inout ProgressSnapshot) -> Void, force: Bool = false) {
        mutate(&live)
        publishSnapshot(force: force)
    }

    /// 单文件分块回调：按「累计基准 + 文件内偏移」更新，基准对不上（乱序/过期回调）直接丢弃。
    private func bumpFileProgress(base: Int64, withinFile: Int64) {
        guard activeFileBase == base else { return }
        live.transferredBytes = base + withinFile
        publishSnapshot()
    }

    private func publishSnapshot(force: Bool = false) {
        if force || Date().timeIntervalSince(lastPublishAt) >= 0.12 {
            progress = live
            lastPublishAt = Date()
            stagedSnapshot = nil
            flushTask?.cancel()
            flushTask = nil
        } else {
            stagedSnapshot = live
            if flushTask == nil {
                flushTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 130_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.flushStaged()
                }
            }
        }
    }

    private func flushStaged() {
        flushTask = nil
        guard let staged = stagedSnapshot else { return }
        progress = staged
        lastPublishAt = Date()
        stagedSnapshot = nil
    }

    private func setPhase(_ phase: Phase, error: String?) {
        live.phase = phase
        live.currentFile = nil
        if error != nil {
            lastError = error
            persistStatus()
        }
        publishSnapshot(force: true)
    }

    private func persistStatus() {
        let defaults = UserDefaults.standard
        if let lastBackupAt {
            defaults.set(lastBackupAt.timeIntervalSince1970, forKey: Self.lastBackupAtKey)
        }
        if let lastRestoreAt {
            defaults.set(lastRestoreAt.timeIntervalSince1970, forKey: Self.lastRestoreAtKey)
        }
        defaults.set(lastError, forKey: Self.lastErrorKey)
    }

    private var env: AppEnvironment { AppEnvironment.shared }

    // MARK: - 备份包内的固定文件名

    static let manifestPath = "manifest.json"
    static let libraryPath = "library.enc"
    static let keyWrapPath = "key.wrap"

    // MARK: - 后台执行器（nonisolated async：跑在全局并发执行器，不占主线程）

    private nonisolated static func encryptInBackground(_ data: Data, masterKey: Data) async throws -> Data {
        let crypto = try FileCrypto(keyData: masterKey)
        return try crypto.encrypt(data)
    }

    private nonisolated static func decryptInBackground(_ data: Data, masterKey: Data) async throws -> Data {
        let crypto = try FileCrypto(keyData: masterKey)
        return try crypto.decrypt(data)
    }

    /// 解封装主密钥。PBKDF2 是秒级 CPU 活，必须离主线程。
    private nonisolated static func unwrapInBackground(
        _ envelope: KeyWrapEnvelope,
        password: String
    ) async throws -> Data {
        try BackupKeyWrapper.unwrap(envelope, password: password)
    }

    private nonisolated static func scanLocalFiles(
        relPaths: [String],
        store: FileStore,
        progress: @escaping @Sendable (Int, Int, Int64) -> Void
    ) async -> LocalScanResult {
        BackupScanner.scanEntries(relPaths: relPaths, store: store, onProgress: progress)
    }

    /// 读取单个本机密文文件。文件缺失如实抛错（清单要诚实，备份不能少内容）。
    private nonisolated static func readFile(relPath: String, store: FileStore) async throws -> Data {
        try store.read(relPath: relPath)
    }

    private nonisolated static func rebuildPhotoThumbnails(
        _ tasks: [ThumbnailRebuildTask],
        store: FileStore,
        masterKey: Data,
        thumbRoot: URL
    ) async -> Int {
        guard let crypto = try? FileCrypto(keyData: masterKey) else { return 0 }
        return BackupThumbnailRebuilder.rebuildPhotoThumbnails(
            tasks, store: store, crypto: crypto, thumbRootURL: thumbRoot
        )
    }

    private static func appVersionText() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}
