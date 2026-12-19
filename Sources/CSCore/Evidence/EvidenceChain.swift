import CryptoKit
import Foundation
import SwiftData

// MARK: - 常量与小工具

/// 证据链的哈希与编码约定（跨平台可复算的唯一契约）。
///
/// 规范（小写 hex，全部按 ASCII 字节拼接）：
/// - 媒体哈希 `mediaHash_n`：对记录主原图（或主视频原文件）的**明文编码字节**算 SHA-256，
///   输出 64 位小写 hex（即 `Photo.originalHash` 的规范化值）。
/// - 存量锚点 `anchor = SHA-256( mediaHash_1 || mediaHash_2 || … || mediaHash_k )`：
///   存量 Capture 按 `captureId` 升序（UTF-8 字节序）排列后直接拼接各自媒体哈希
///   （无分隔符、小写 hex ASCII），空库时为 `SHA-256(空字节)`。
/// - 增量链 `H(n) = SHA-256( ASCII(mediaHash_n) || ASCII(H(n-1)) )`，
///   其中 `H(0) = anchor`，`mediaHash_n` 与 `H(n-1)` 均为 64 位小写 hex 字符串。
/// - 链头 `head`：有增量段时为最后一条链哈希，否则等于存量锚点。
public enum EvidenceChainHasher {

    public static let algorithmName = "SHA-256"
    public static let formulaText = "H(n) = SHA-256( ASCII(mediaHash_n) || ASCII(H(n-1)) )"

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    /// 空字节的 SHA-256（空库 / 无存量记录的创世锚点）。
    public static let emptyAnchor = sha256Hex(Data())

    /// 是否为 64 位小写 hex。
    public static func isValidHash(_ text: String) -> Bool {
        guard text.count == 64 else { return false }
        return text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    /// 按 captureId 的 UTF-8 字节序升序排列（跨平台一致，不依赖 locale）。
    public static func sortedById(_ records: [EvidenceChainAnchorRecord]) -> [EvidenceChainAnchorRecord] {
        records.sorted { $0.captureId.utf8.lexicographicallyPrecedes($1.captureId.utf8) }
    }

    /// 存量锚点：按 captureId 升序拼接媒体哈希后算 SHA-256。
    public static func anchorDigest(records: [EvidenceChainAnchorRecord]) -> String {
        let concatenated = sortedById(records).map(\.mediaHash).joined()
        return sha256Hex(concatenated)
    }

    /// 单条增量链哈希：`SHA-256( ASCII(mediaHash) || ASCII(previousHash) )`。
    public static func chainHash(mediaHash: String, previousHash: String) -> String {
        sha256Hex(mediaHash + previousHash)
    }
}

/// hex ↔ Data 转换（证据链状态与时间戳客户端共用）。
enum EvidenceHex {
    static func encode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func decode(_ text: String) -> Data? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return Data(bytes)
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x61 + 10
        case 0x41...0x46: return byte - 0x41 + 10
        default: return nil
        }
    }
}

// MARK: - 主媒体哈希

/// 一条 Capture 入链所用的「主媒体」规则与媒体哈希解析。
public enum EvidenceChainMedia {

    /// 主媒体照片：优先 `.cover`（且已有 originalHash），其次视频，再次任一有哈希的照片；
    /// 同角色按 photo.id 升序取第一张，保证跨设备确定性。
    public static func primaryPhoto(of capture: Capture) -> Photo? {
        let sorted = capture.photos.sorted {
            $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        if let cover = sorted.first(where: { $0.role == .cover && hasHash($0) }) {
            return cover
        }
        if let video = sorted.first(where: { $0.role == .video && hasHash($0) }) {
            return video
        }
        return sorted.first(where: hasHash) ?? sorted.first
    }

    private static func hasHash(_ photo: Photo) -> Bool {
        !normalizedHash(photo.originalHash).isEmpty
    }

    /// 规范化哈希：去空白、转小写；无值返回空串。
    public static func normalizedHash(_ raw: String?) -> String {
        (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 记录的主媒体哈希（取库里拍摄瞬间记录的 `Photo.originalHash`）；无媒体时为空串。
    public static func mediaHash(of capture: Capture) -> String {
        guard let photo = primaryPhoto(of: capture) else { return "" }
        return normalizedHash(photo.originalHash)
    }
}

/// 从落盘文件核对/复算媒体哈希的结果。
public struct EvidenceMediaProbe: Equatable, Sendable {
    /// 实际媒体哈希；文件缺失或无法解密时为 nil。
    /// 提供密钥时为解密后复算值；未提供密钥时退回库内 `Photo.originalHash`。
    public var hash: String?
    /// 库内 `Photo.originalHash` 的规范化值（空串 → nil），用于发现元数据被改。
    public var storedHash: String?
    /// 媒体文件是否存在（仅当调用方要求检查文件时有效）。
    public var fileMissing: Bool
    /// 文件存在但无法读取/解密。
    public var unreadable: Bool
    /// 主媒体的库内相对路径。
    public var path: String?

    public init(
        hash: String?,
        storedHash: String? = nil,
        fileMissing: Bool = false,
        unreadable: Bool = false,
        path: String? = nil
    ) {
        self.hash = hash
        self.storedHash = storedHash
        self.fileMissing = fileMissing
        self.unreadable = unreadable
        self.path = path
    }
}

public enum EvidenceChainMediaResolver {

    /// 解析记录当前的主媒体哈希。
    ///
    /// - 提供 `crypto` 且文件存在：解密后对明文重新算 SHA-256（最强核对，能发现磁盘字节被改）。
    /// - 未提供 `crypto`：退回库内 `Photo.originalHash`（拍摄瞬间记录值），仍核对文件存在性。
    /// - 文件缺失：`fileMissing = true`，`hash = nil`。
    public static func probe(
        capture: Capture,
        store: FileStore,
        crypto: FileCrypto?,
        checkFiles: Bool = true
    ) -> EvidenceMediaProbe {
        guard let photo = EvidenceChainMedia.primaryPhoto(of: capture) else {
            return EvidenceMediaProbe(hash: nil, path: nil)
        }
        let path = photo.originalPath
        let storedHash = EvidenceChainMedia.normalizedHash(photo.originalHash)
        let fallbackHash: String? = storedHash.isEmpty ? nil : storedHash
        let stored: String? = fallbackHash

        guard checkFiles else {
            return EvidenceMediaProbe(hash: fallbackHash, storedHash: stored, path: path.isEmpty ? nil : path)
        }
        guard !path.isEmpty else {
            return EvidenceMediaProbe(hash: fallbackHash, storedHash: stored, path: nil)
        }
        let exists = (try? store.exists(relativePath: path)) ?? false
        guard exists else {
            return EvidenceMediaProbe(hash: nil, storedHash: stored, fileMissing: true, path: path)
        }
        guard let crypto else {
            return EvidenceMediaProbe(hash: fallbackHash, storedHash: stored, path: path)
        }
        do {
            let cipher = try store.read(relPath: path)
            let plain = try crypto.decrypt(cipher)
            return EvidenceMediaProbe(
                hash: EvidenceChainHasher.sha256Hex(plain),
                storedHash: stored,
                path: path
            )
        } catch {
            return EvidenceMediaProbe(hash: nil, storedHash: stored, unreadable: true, path: path)
        }
    }
}

// MARK: - 链状态模型

/// 存量锚点段的一条记录：captureId 与入锚点时的媒体哈希。
public struct EvidenceChainAnchorRecord: Codable, Equatable, Sendable {
    public var captureId: String
    /// 小写 hex；空串表示该记录当时没有媒体哈希（拼接时贡献空串）。
    public var mediaHash: String

    public init(captureId: String, mediaHash: String) {
        self.captureId = captureId
        self.mediaHash = mediaHash
    }
}

/// 增量链段的一条记录。
public struct EvidenceChainEntry: Codable, Equatable, Sendable {
    /// 从 1 开始连续递增的链序号。
    public var sequence: Int
    public var captureId: String
    public var mediaHash: String
    public var previousHash: String
    public var chainHash: String

    public init(
        sequence: Int,
        captureId: String,
        mediaHash: String,
        previousHash: String,
        chainHash: String
    ) {
        self.sequence = sequence
        self.captureId = captureId
        self.mediaHash = mediaHash
        self.previousHash = previousHash
        self.chainHash = chainHash
    }
}

/// 证据链状态（持久化在 `Evidence/chain-state.json`，不新增 SwiftData 实体、不动 schema）。
public struct EvidenceChainState: Codable, Equatable, Sendable {

    public static let currentVersion = 1

    public var version: Int
    public var algorithm: String
    /// 存量锚点（创世段摘要）。
    public var anchor: String
    /// 存量锚点段明细（按 captureId 升序）。
    public var anchorRecords: [EvidenceChainAnchorRecord]
    /// 增量链段明细（按追加顺序）。
    public var entries: [EvidenceChainEntry]
    public var createdAt: Date
    public var updatedAt: Date
    /// 状态文件自校验摘要（SHA-256 over canonical string，不含本字段）。
    public var checksum: String?

    public init(
        version: Int = EvidenceChainState.currentVersion,
        algorithm: String = EvidenceChainHasher.algorithmName,
        anchor: String,
        anchorRecords: [EvidenceChainAnchorRecord],
        entries: [EvidenceChainEntry],
        createdAt: Date,
        updatedAt: Date,
        checksum: String? = nil
    ) {
        self.version = version
        self.algorithm = algorithm
        self.anchor = anchor
        self.anchorRecords = anchorRecords
        self.entries = entries
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.checksum = checksum
    }

    /// 链头：有增量段取最后一条链哈希，否则等于存量锚点。
    public var head: String {
        entries.last?.chainHash ?? anchor
    }

    public var legacyCount: Int { anchorRecords.count }
    public var incrementalCount: Int { entries.count }
    public var totalCount: Int { anchorRecords.count + entries.count }

    /// 全部入链 captureId（存量按 id 升序在前，增量按链序在后）。
    public var orderedCaptureIds: [String] {
        anchorRecords.map(\.captureId) + entries.map(\.captureId)
    }

    /// 备份 manifest / PDF / 说明页使用的链摘要。
    public var summary: EvidenceChainSummary {
        EvidenceChainSummary(
            algorithm: algorithm,
            anchor: anchor,
            head: head,
            count: totalCount,
            legacyCount: legacyCount,
            updatedAt: updatedAt,
            orderedCaptureIds: orderedCaptureIds
        )
    }

    /// 状态文件自校验摘要。只覆盖链结构字段（算法/锚点/明细/版本），
    /// 日期按整秒参与，保证编码往返后稳定。
    public func computeChecksum() -> String {
        var lines: [String] = []
        lines.append("v\(version)|\(algorithm)|\(anchor)")
        for record in anchorRecords {
            lines.append("A|\(record.captureId)|\(record.mediaHash)")
        }
        for entry in entries {
            lines.append("E|\(entry.sequence)|\(entry.captureId)|\(entry.mediaHash)|\(entry.previousHash)|\(entry.chainHash)")
        }
        lines.append("T|\(Int(createdAt.timeIntervalSince1970))|\(Int(updatedAt.timeIntervalSince1970))")
        return EvidenceChainHasher.sha256Hex(lines.joined(separator: "\n"))
    }
}

/// 链摘要（写入备份 manifest `evidenceChain` 字段、PDF 封面等）。
///
/// `orderedCaptureIds` 与 `legacyCount` 让恢复端可以按顺序重建链状态并核对锚点/链头；
/// 可选字段为 nil 时 JSON 中省略键。
public struct EvidenceChainSummary: Codable, Equatable, Sendable {
    /// 算法标识，固定 `"SHA-256"`。
    public var algorithm: String
    /// 存量锚点（小写 hex）。
    public var anchor: String
    /// 链头（小写 hex）。
    public var head: String
    /// 入链记录总数（存量 + 增量）。
    public var count: Int
    /// 存量锚点段条数（`orderedCaptureIds` 前 legacyCount 个）。
    public var legacyCount: Int?
    /// 链更新时间（UTC）。
    public var updatedAt: Date
    /// 入链顺序：存量按 id 升序在前，增量按链序在后（供备份恢复时重建链状态）。
    public var orderedCaptureIds: [String]?

    public init(
        algorithm: String = EvidenceChainHasher.algorithmName,
        anchor: String,
        head: String,
        count: Int,
        legacyCount: Int? = nil,
        updatedAt: Date,
        orderedCaptureIds: [String]? = nil
    ) {
        self.algorithm = algorithm
        self.anchor = anchor
        self.head = head
        self.count = count
        self.legacyCount = legacyCount
        self.updatedAt = updatedAt
        self.orderedCaptureIds = orderedCaptureIds
    }
}

// MARK: - 错误

public enum EvidenceChainError: Error, Equatable, LocalizedError {
    case stateNotFound
    case stateCorrupted(String)
    case stateIntegrityFailed(expected: String, actual: String)
    case unsupportedStateVersion(Int)
    case invalidSummary(String)

    public var errorDescription: String? {
        switch self {
        case .stateNotFound:
            return "尚未建立证据链状态"
        case .stateCorrupted(let detail):
            return "证据链状态损坏：\(detail)"
        case .stateIntegrityFailed:
            return "证据链状态文件校验不一致，可能被篡改"
        case .unsupportedStateVersion(let version):
            return "证据链状态版本 \(version) 不受支持"
        case .invalidSummary(let detail):
            return "备份中的证据链摘要无效：\(detail)"
        }
    }
}

// MARK: - 校验报告

/// 校验发现的结构化条目。
public enum EvidenceChainFinding: Equatable, Sendable, CustomStringConvertible {
    /// 状态文件自校验摘要不符（状态文件被改动）。
    case stateIntegrityFailed(expected: String, actual: String)
    /// 状态里的锚点与按存量明细复算的锚点不一致。
    case anchorDigestMismatch(stored: String, recomputed: String)
    /// 存量记录在库中已不存在。
    case anchorRecordMissing(captureId: String)
    /// 存量记录的当前媒体哈希与入锚点时不一致（记录/文件被改）。
    case anchorRecordAltered(captureId: String, expectedMediaHash: String, actualMediaHash: String?)
    /// 增量记录在库中已不存在。
    case recordMissing(captureId: String)
    /// 增量记录的当前媒体哈希与入链时不一致。
    case recordAltered(captureId: String, expectedMediaHash: String, actualMediaHash: String?)
    /// 媒体文件缺失（库里有记录，磁盘上找不到原文件）。
    case mediaFileMissing(captureId: String, path: String)
    /// 媒体文件存在但无法读取/解密。
    case mediaFileUnreadable(captureId: String, path: String)
    /// 链序断裂：序号不连续或 previousHash 对不上前一条链哈希（乱序/插删）。
    case orderBroken(
        sequence: Int,
        expectedSequence: Int,
        expectedPreviousHash: String,
        actualPreviousHash: String
    )
    /// 某条增量记录的链哈希与按公式复算结果不一致。
    case chainHashMismatch(sequence: Int, captureId: String, stored: String, recomputed: String)
    /// 状态里记录的链头与按明细复算的链头不一致。
    case headMismatch(stored: String, recomputed: String)
    /// 库中存在未入链的记录（新增但尚未同步）。
    case unlinkedCapture(captureId: String)
    /// 本机链状态与备份 manifest 摘要不一致。
    case manifestMismatch(field: String, manifest: String, local: String)

    public var description: String {
        switch self {
        case .stateIntegrityFailed:
            return "链状态文件自校验不一致"
        case .anchorDigestMismatch:
            return "存量锚点与明细复算不一致"
        case .anchorRecordMissing(let id):
            return "存量记录缺失：\(id)"
        case .anchorRecordAltered(let id, _, _):
            return "存量记录媒体哈希被改动：\(id)"
        case .recordMissing(let id):
            return "增量记录缺失：\(id)"
        case .recordAltered(let id, _, _):
            return "增量记录媒体哈希被改动：\(id)"
        case .mediaFileMissing(let id, let path):
            return "媒体文件缺失：\(id)（\(path)）"
        case .mediaFileUnreadable(let id, let path):
            return "媒体文件无法读取：\(id)（\(path)）"
        case .orderBroken(let sequence, _, _, _):
            return "链序断裂：第 \(sequence) 条"
        case .chainHashMismatch(let sequence, let id, _, _):
            return "链哈希不一致：第 \(sequence) 条（\(id)）"
        case .headMismatch:
            return "链头与复算结果不一致"
        case .unlinkedCapture(let id):
            return "存在未入链记录：\(id)"
        case .manifestMismatch(let field, _, _):
            return "与备份清单不一致：\(field)"
        }
    }
}

/// 证据链校验报告。
public struct EvidenceChainVerificationReport: Equatable, Sendable {
    public var anchor: String
    public var head: String
    public var legacyCount: Int
    public var incrementalCount: Int
    public var findings: [EvidenceChainFinding]

    public init(
        anchor: String,
        head: String,
        legacyCount: Int,
        incrementalCount: Int,
        findings: [EvidenceChainFinding]
    ) {
        self.anchor = anchor
        self.head = head
        self.legacyCount = legacyCount
        self.incrementalCount = incrementalCount
        self.findings = findings
    }

    public var totalCount: Int { legacyCount + incrementalCount }
    public var isValid: Bool { findings.isEmpty }
}
