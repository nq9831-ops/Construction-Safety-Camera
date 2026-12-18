import CryptoKit
import Foundation

// MARK: - 哈希

/// 备份链路共用的哈希工具。与拍摄管线同款：SHA-256，小写 hex。
public enum BackupHashing {

    /// 数据的 SHA-256（小写 hex）。清单里的哈希、本机复算、备份包校验全部用它，
    /// 保证三处可比对。
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

// MARK: - 校验

/// 单个文件的校验失败详情。
public struct FileVerificationFailure: Equatable, Sendable, Identifiable {
    /// 库内相对路径。
    public let path: String
    /// 清单里登记的哈希。
    public let expectedSHA256: String
    /// 实际算出的哈希。
    public let actualSHA256: String

    public var id: String { path }

    public init(path: String, expectedSHA256: String, actualSHA256: String) {
        self.path = path
        self.expectedSHA256 = expectedSHA256
        self.actualSHA256 = actualSHA256
    }
}

/// 备份包文件的哈希校验。
///
/// 取证场景铁律：任何哈希不一致都要**如实报告为校验失败**，绝不静默跳过——
/// 静默跳过等于把「备份损坏」伪装成「备份成功」，等用户需要恢复时才发现就晚了。
public enum BackupVerifier {

    /// 校验字节是否与清单条目一致。
    /// - Returns: 一致返回 `nil`；不一致返回失败详情（含实际哈希）。
    public static func verify(_ data: Data, expected entry: BackupFileEntry) -> FileVerificationFailure? {
        let actual = BackupHashing.sha256Hex(of: data)
        guard actual == entry.sha256 else {
            return FileVerificationFailure(
                path: entry.path,
                expectedSHA256: entry.sha256,
                actualSHA256: actual
            )
        }
        return nil
    }
}

// MARK: - 恢复决策

/// 恢复阶段对单个文件的处置决策。纯函数产物，App 层编排器按它执行落盘。
public enum RestoreFileDecision: Equatable, Sendable {
    /// 本机字节与备份一致且两边主密钥相同：无需任何处理。
    case alreadySynchronized
    /// 本机字节与备份一致，但本机主密钥与备份密钥不同：用备份密钥解出明文、
    /// 按本机密钥重新加密后原地替换——恢复完成后整库只保留本机一把密钥。
    case rewrapInPlace(cipherText: Data)
    /// 备份版本需要落地到本机（本机缺失、或本机字节不同且无本机记录占用）。
    /// 密文已按**本机密钥**加密。
    case writeRestored(cipherText: Data)
    /// 该路径已被本机既有记录占用，且本机字节与备份不同：按非破坏性原则
    /// 保留本机版本，备份版本仅校验不落地。如实报告，不静默。
    case conflictKeptLocal
    /// 备份包里的字节与清单哈希不符：如实报告为校验失败，恢复继续处理其余文件。
    case verificationFailed(expectedSHA256: String, actualSHA256: String)
}

/// 恢复阶段单文件决策的纯函数。
///
/// 不同主密钥的备份如何恢复（方案落点）：
///
/// 备份包里的媒体密文是**源设备主密钥**（Ks）加密的；换机后本机主密钥是 Kt。
/// 恢复时先从 key.wrap 用备份密码解出 Ks，每个文件再走：
/// `Ks 解密 → 明文 → Kt 重新加密 → 落本机沙盒`。
/// 于是恢复完成后本机只有一把 Kt，旧库新库统一；清单哈希对密文算，
/// 所以「本机字节是否等于备份字节」不受重加密影响，逻辑自洽。
public enum RestoreFileResolver {

    /// 计算单个文件的处置决策。
    ///
    /// - Parameters:
    ///   - entry: 清单条目（目标状态）。
    ///   - localData: 本机该路径现有字节；`nil` = 本机没有这个文件。
    ///   - downloadedData: 从备份包读出的字节。本机字节已与清单一致时传 `nil`
    ///     （无需下载）；否则必须给出，函数内部会先做哈希校验。
    ///   - localPathIsOwned: 该路径是否已被本机既有记录占用
    ///     （`LibrarySerializer.referencedRelPaths(in:)` 的结果）。
    ///   - keysDiffer: 本机主密钥与备份密钥是否不同。
    ///   - sourceCrypto: 用备份包密钥构造的加解密器（解出 Ks 后构造）。
    ///   - targetCrypto: 本机密钥的加解密器。
    public static func resolve(
        entry: BackupFileEntry,
        localData: Data?,
        downloadedData: Data?,
        localPathIsOwned: Bool,
        keysDiffer: Bool,
        sourceCrypto: FileCrypto,
        targetCrypto: FileCrypto
    ) -> RestoreFileDecision {
        // 分支一：本机字节已与清单一致（同一台设备，或上次恢复的遗留）。
        if downloadedData == nil {
            guard let localData else {
                // 编排器约定：downloadedData == nil 仅在本机哈希一致时出现。
                // 出现 nil 且无本机字节属于调用方失误，按校验失败如实上报。
                return .verificationFailed(
                    expectedSHA256: entry.sha256,
                    actualSHA256: "(本机缺失且未提供下载字节)"
                )
            }
            if keysDiffer {
                // 本机字节是备份密文（Ks 加密），但整库要统一到本机密钥：
                // 解出明文后按 Kt 重加密原地替换。
                return rewrap(localData, entry: entry, sourceCrypto: sourceCrypto, targetCrypto: targetCrypto)
            }
            return .alreadySynchronized
        }

        // 分支二：拿到了备份包里的字节，先校验哈希（铁律：不一致如实报告）。
        guard let downloadedData else {
            // 到不了这里：分支一已处理 downloadedData == nil 的情况。
            return .verificationFailed(
                expectedSHA256: entry.sha256,
                actualSHA256: "(本机缺失且未提供下载字节)"
            )
        }
        if let failure = BackupVerifier.verify(downloadedData, expected: entry) {
            return .verificationFailed(
                expectedSHA256: failure.expectedSHA256,
                actualSHA256: failure.actualSHA256
            )
        }

        // 分支三：本机有记录占用该路径且本机字节与备份不同——非破坏性，保留本机。
        if localPathIsOwned, localData != nil {
            return .conflictKeptLocal
        }

        // 分支四：落地备份版本。无论 keysDiffer 与否，落盘的一律是本机密钥的密文，
        // 恢复完成后整库只有一把密钥（这是「不同主密钥备份可恢复」的核心）。
        do {
            let plain = try sourceCrypto.decrypt(downloadedData)
            let cipher = try keysDiffer ? targetCrypto.encrypt(plain) : downloadedData
            return .writeRestored(cipherText: cipher)
        } catch {
            // 备份密钥解不开（清单对得上但密文不是这把密钥加密的）：
            // 按校验失败处理，如实报告而不是写进坏数据。
            return .verificationFailed(
                expectedSHA256: entry.sha256,
                actualSHA256: "(密文解密失败：\(error))"
            )
        }
    }

    /// 本机字节与备份一致但密钥不同时的原地重封装。
    private static func rewrap(
        _ localData: Data,
        entry: BackupFileEntry,
        sourceCrypto: FileCrypto,
        targetCrypto: FileCrypto
    ) -> RestoreFileDecision {
        do {
            let plain = try sourceCrypto.decrypt(localData)
            return .rewrapInPlace(cipherText: try targetCrypto.encrypt(plain))
        } catch {
            return .verificationFailed(
                expectedSHA256: entry.sha256,
                actualSHA256: "(密文解密失败：\(error))"
            )
        }
    }
}

// MARK: - 本地清点

/// 本机文件清点结果。
public struct LocalScanResult: Equatable, Sendable {
    /// 读得到并算出哈希的条目（进入备份清单）。
    public var entries: [BackupFileEntry]
    /// 记录在案但读不到字节的路径（文件丢失/损坏）。**如实报告**，
    /// 不进清单也不静默——这些内容没有备份，用户需要知道。
    public var unreadablePaths: [String]

    public init(entries: [BackupFileEntry], unreadablePaths: [String]) {
        self.entries = entries
        self.unreadablePaths = unreadablePaths
    }
}

/// 本机文件清点（备份前的准备步骤）。
public enum BackupScanner {

    /// 逐个读取相对路径对应的文件并计算哈希。`onProgress` 每完成一个文件回调一次。
    ///
    /// 单个文件读失败不中断整轮备份（继续备份其余内容），但路径会记入
    /// `unreadablePaths` 由编排器如实报告。
    public static func scanEntries(
        relPaths: [String],
        store: FileStore,
        onProgress: ((Int, Int, Int64) -> Void)? = nil
    ) -> LocalScanResult {
        var entries: [BackupFileEntry] = []
        entries.reserveCapacity(relPaths.count)
        var unreadable: [String] = []
        var cumulativeBytes: Int64 = 0

        for (index, path) in relPaths.enumerated() {
            if let data = try? store.read(relPath: path) {
                entries.append(
                    BackupFileEntry(
                        path: path,
                        byteCount: data.count,
                        sha256: BackupHashing.sha256Hex(of: data)
                    )
                )
                cumulativeBytes += Int64(data.count)
            } else {
                unreadable.append(path)
            }
            onProgress?(index + 1, relPaths.count, cumulativeBytes)
        }
        return LocalScanResult(entries: entries, unreadablePaths: unreadable)
    }
}
