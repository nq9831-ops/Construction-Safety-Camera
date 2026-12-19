import Foundation
import SwiftData

/// 证据链的持久化、同步追加与校验服务。
///
/// 状态文件落在 `FileStore` 根目录下的 `Evidence/chain-state.json`：
/// - 走 `FileStore.write` 原子落盘，iOS 上自动带 `isExcludedFromBackup`；
/// - 写入后再设 `FileProtectionType.complete`（与数据库文件同级，设备锁屏后不可读）；
/// - 不新增 SwiftData 实体、不改 schema 15。
///
/// 存量衔接契约：首次 `sync` 时把当时库里的全部 Capture 按 id 升序拼接媒体哈希
/// 算出「存量锚点」作为创世段（不改存量数据与哈希）；之后新入库的 Capture 在下次
/// `sync` 时按 `(capturedAt, id)` 顺序自锚点续链。
public struct EvidenceChainService: Sendable {

    /// 链状态在 `FileStore` 内的相对路径。
    public static let stateRelPath = "Evidence/chain-state.json"

    public let store: FileStore

    public init(store: FileStore) {
        self.store = store
    }

    // MARK: - 持久化

    /// 读取链状态。
    ///
    /// - Parameter validateChecksum: 为 true 时自校验摘要不符直接抛
    ///   `stateIntegrityFailed`；校验流程传 false 以便把不一致如实记入报告。
    public func loadState(validateChecksum: Bool = true) throws -> EvidenceChainState {
        let data: Data
        do {
            data = try store.read(relPath: Self.stateRelPath)
        } catch FileStoreError.fileNotFound {
            throw EvidenceChainError.stateNotFound
        } catch {
            throw EvidenceChainError.stateCorrupted("读取链状态失败：\(error.localizedDescription)")
        }

        let state: EvidenceChainState
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            state = try decoder.decode(EvidenceChainState.self, from: data)
        } catch {
            throw EvidenceChainError.stateCorrupted("链状态无法解析：\(error.localizedDescription)")
        }
        guard state.version == EvidenceChainState.currentVersion else {
            throw EvidenceChainError.unsupportedStateVersion(state.version)
        }
        if validateChecksum, let stored = state.checksum {
            let actual = state.computeChecksum()
            guard stored == actual else {
                throw EvidenceChainError.stateIntegrityFailed(expected: stored, actual: actual)
            }
        }
        return state
    }

    /// 写入链状态（自动重算自校验摘要并原子落盘）。
    public func saveState(_ state: EvidenceChainState) throws {
        var normalized = state
        normalized.createdAt = Self.wholeSeconds(normalized.createdAt)
        normalized.updatedAt = Self.wholeSeconds(normalized.updatedAt)
        normalized.checksum = normalized.computeChecksum()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try store.write(data, to: Self.stateRelPath)

        #if os(iOS)
        // 与数据库同级的文件保护：锁屏后不可读取。
        let target = store.root.appendingPathComponent(Self.stateRelPath)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: target.path
        )
        #endif
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    // MARK: - 同步 / 追加

    /// 初始化或同步证据链。
    ///
    /// - 首次启用（无状态文件）：把库里全部存量 Capture 按 id 升序算存量锚点，作为创世段；
    /// - 已有状态：把尚未入链的 Capture 按 `(capturedAt, id)` 升序追加到增量段；
    /// - 链只追加不删除：已被删除的记录不会从链中移除，校验时会如实报告缺失。
    @MainActor
    public func sync(in context: ModelContext, now: Date = .now) throws -> EvidenceChainState {
        let captures = try context.fetch(FetchDescriptor<Capture>())
        var mediaById: [String: String] = [:]
        for capture in captures {
            mediaById[capture.id] = EvidenceChainMedia.mediaHash(of: capture)
        }

        let existing: EvidenceChainState?
        do {
            existing = try loadState()
        } catch EvidenceChainError.stateNotFound {
            existing = nil
        }

        if var state = existing {
            let linked = Set(state.anchorRecords.map(\.captureId))
                .union(state.entries.map(\.captureId))
            let unlinked = captures
                .filter { !linked.contains($0.id) }
                .sorted { lhs, rhs in
                    if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                    return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8)
                }
            guard !unlinked.isEmpty else { return state }

            var sequence = state.entries.count
            var previous = state.head
            for capture in unlinked {
                sequence += 1
                let mediaHash = mediaById[capture.id] ?? ""
                let chainHash = EvidenceChainHasher.chainHash(
                    mediaHash: mediaHash,
                    previousHash: previous
                )
                state.entries.append(
                    EvidenceChainEntry(
                        sequence: sequence,
                        captureId: capture.id,
                        mediaHash: mediaHash,
                        previousHash: previous,
                        chainHash: chainHash
                    )
                )
                previous = chainHash
            }
            state.updatedAt = now
            try saveState(state)
            return try loadState()
        } else {
            let sorted = captures.sorted {
                $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
            }
            let records = sorted.map {
                EvidenceChainAnchorRecord(captureId: $0.id, mediaHash: mediaById[$0.id] ?? "")
            }
            let anchor = EvidenceChainHasher.anchorDigest(records: records)
            let state = EvidenceChainState(
                anchor: anchor,
                anchorRecords: records,
                entries: [],
                createdAt: now,
                updatedAt: now
            )
            try saveState(state)
            return try loadState()
        }
    }

    /// 同步并返回链摘要（备份 manifest / PDF 封面用）。
    /// 链状态损坏或被篡改时返回 nil（不静默覆盖，也不阻断备份/导出主流程）。
    @MainActor
    public func syncSummary(in context: ModelContext, now: Date = .now) -> EvidenceChainSummary? {
        guard let state = try? sync(in: context, now: now) else { return nil }
        return state.summary
    }

    /// 只读取当前摘要，不触发同步（无状态时返回 nil）。
    public func currentSummary() -> EvidenceChainSummary? {
        guard let state = try? loadState() else { return nil }
        return state.summary
    }

    // MARK: - 校验

    /// 校验当前链状态与库内记录 / 媒体文件是否一致。
    ///
    /// - Parameters:
    ///   - crypto: 提供时解密原文件并对其明文重新算 SHA-256；不提供时退回
    ///     `Photo.originalHash`（仍核对文件是否存在）。
    ///   - checkMediaFiles: 是否检查磁盘文件存在性/可解密性。
    @MainActor
    public func verify(
        in context: ModelContext,
        crypto: FileCrypto? = nil,
        checkMediaFiles: Bool = true
    ) throws -> EvidenceChainVerificationReport {
        let state = try loadState(validateChecksum: false)
        return try verify(state: state, in: context, crypto: crypto, checkMediaFiles: checkMediaFiles)
    }

    /// 对指定链状态做校验（供测试与校验说明页复用）。
    @MainActor
    public func verify(
        state: EvidenceChainState,
        in context: ModelContext,
        crypto: FileCrypto? = nil,
        checkMediaFiles: Bool = true
    ) throws -> EvidenceChainVerificationReport {
        let captures = try context.fetch(FetchDescriptor<Capture>())
        var captureById: [String: Capture] = [:]
        for capture in captures {
            captureById[capture.id] = capture
        }
        var findings: [EvidenceChainFinding] = []

        // 1. 状态文件自校验摘要
        if let stored = state.checksum {
            let actual = state.computeChecksum()
            if stored != actual {
                findings.append(.stateIntegrityFailed(expected: stored, actual: actual))
            }
        }

        // 2. 存量锚点摘要复算
        let recomputedAnchor = EvidenceChainHasher.anchorDigest(records: state.anchorRecords)
        if recomputedAnchor != state.anchor {
            findings.append(.anchorDigestMismatch(stored: state.anchor, recomputed: recomputedAnchor))
        }

        // 3. 存量锚点段逐条核对
        for record in state.anchorRecords {
            guard let capture = captureById[record.captureId] else {
                findings.append(.anchorRecordMissing(captureId: record.captureId))
                continue
            }
            let probe = EvidenceChainMediaResolver.probe(
                capture: capture,
                store: store,
                crypto: crypto,
                checkFiles: checkMediaFiles
            )
            if probe.fileMissing {
                findings.append(.mediaFileMissing(captureId: capture.id, path: probe.path ?? ""))
                continue
            }
            if probe.unreadable {
                findings.append(.mediaFileUnreadable(captureId: capture.id, path: probe.path ?? ""))
                continue
            }
            let expected = record.mediaHash
            let stored = probe.storedHash ?? ""
            if let actual = probe.hash, actual != expected {
                findings.append(
                    .anchorRecordAltered(
                        captureId: capture.id,
                        expectedMediaHash: expected,
                        actualMediaHash: actual
                    )
                )
            } else if stored != expected {
                findings.append(
                    .anchorRecordAltered(
                        captureId: capture.id,
                        expectedMediaHash: expected,
                        actualMediaHash: stored.isEmpty ? nil : stored
                    )
                )
            }
        }

        // 4. 增量段：链序 + 链哈希 + 记录/媒体核对
        var previous = state.anchor
        for (offset, entry) in state.entries.enumerated() {
            let expectedSequence = offset + 1
            if entry.sequence != expectedSequence || entry.previousHash != previous {
                findings.append(
                    .orderBroken(
                        sequence: entry.sequence,
                        expectedSequence: expectedSequence,
                        expectedPreviousHash: previous,
                        actualPreviousHash: entry.previousHash
                    )
                )
            }
            let recomputedChain = EvidenceChainHasher.chainHash(
                mediaHash: entry.mediaHash,
                previousHash: entry.previousHash
            )
            if recomputedChain != entry.chainHash {
                findings.append(
                    .chainHashMismatch(
                        sequence: entry.sequence,
                        captureId: entry.captureId,
                        stored: entry.chainHash,
                        recomputed: recomputedChain
                    )
                )
            }
            previous = entry.chainHash

            guard let capture = captureById[entry.captureId] else {
                findings.append(.recordMissing(captureId: entry.captureId))
                continue
            }
            let probe = EvidenceChainMediaResolver.probe(
                capture: capture,
                store: store,
                crypto: crypto,
                checkFiles: checkMediaFiles
            )
            if probe.fileMissing {
                findings.append(.mediaFileMissing(captureId: capture.id, path: probe.path ?? ""))
                continue
            }
            if probe.unreadable {
                findings.append(.mediaFileUnreadable(captureId: capture.id, path: probe.path ?? ""))
                continue
            }
            let expected = entry.mediaHash
            let stored = probe.storedHash ?? ""
            if let actual = probe.hash, actual != expected {
                findings.append(
                    .recordAltered(
                        captureId: capture.id,
                        expectedMediaHash: expected,
                        actualMediaHash: actual
                    )
                )
            } else if stored != expected {
                findings.append(
                    .recordAltered(
                        captureId: capture.id,
                        expectedMediaHash: expected,
                        actualMediaHash: stored.isEmpty ? nil : stored
                    )
                )
            }
        }

        // 5. 链头核对
        let recomputedHead = state.entries.last?.chainHash ?? state.anchor
        if state.head != recomputedHead {
            findings.append(.headMismatch(stored: state.head, recomputed: recomputedHead))
        }

        // 6. 库中未入链的记录（新增未同步）
        let linked = Set(state.anchorRecords.map(\.captureId))
            .union(state.entries.map(\.captureId))
        for capture in captures where !linked.contains(capture.id) {
            findings.append(.unlinkedCapture(captureId: capture.id))
        }

        return EvidenceChainVerificationReport(
            anchor: state.anchor,
            head: state.head,
            legacyCount: state.anchorRecords.count,
            incrementalCount: state.entries.count,
            findings: findings
        )
    }

    /// 与备份 manifest 的 `evidenceChain` 摘要对照（恢复后核验用）。
    @MainActor
    public func verify(
        against summary: EvidenceChainSummary,
        in context: ModelContext,
        crypto: FileCrypto? = nil,
        checkMediaFiles: Bool = true
    ) throws -> EvidenceChainVerificationReport {
        let state = try loadState(validateChecksum: false)
        var report = try verify(
            state: state,
            in: context,
            crypto: crypto,
            checkMediaFiles: checkMediaFiles
        )
        if summary.algorithm != state.algorithm {
            report.findings.append(
                .manifestMismatch(field: "algorithm", manifest: summary.algorithm, local: state.algorithm)
            )
        }
        if summary.anchor != state.anchor {
            report.findings.append(
                .manifestMismatch(field: "anchor", manifest: summary.anchor, local: state.anchor)
            )
        }
        if summary.head != state.head {
            report.findings.append(
                .manifestMismatch(field: "head", manifest: summary.head, local: state.head)
            )
        }
        if summary.count != state.totalCount {
            report.findings.append(
                .manifestMismatch(field: "count", manifest: String(summary.count), local: String(state.totalCount))
            )
        }
        return report
    }

    // MARK: - 备份恢复后重建链状态

    /// 用备份 manifest 的链摘要重建本机链状态（恢复后本机尚无链状态时调用）。
    ///
    /// 按 `orderedCaptureIds`（前 `legacyCount` 个为存量段，其余为增量段）对恢复后的
    /// Capture 重算锚点与链，必须与摘要的 anchor / head 完全一致才落盘；
    /// 不一致抛 `invalidSummary`，绝不写入一个对不上的状态。
    @MainActor
    public func restore(
        from summary: EvidenceChainSummary,
        in context: ModelContext,
        now: Date = .now
    ) throws -> EvidenceChainState {
        guard summary.algorithm == EvidenceChainHasher.algorithmName else {
            throw EvidenceChainError.invalidSummary("不支持的算法：\(summary.algorithm)")
        }
        guard let ordered = summary.orderedCaptureIds else {
            throw EvidenceChainError.invalidSummary("缺少 orderedCaptureIds，无法重建链状态")
        }
        guard Set(ordered).count == ordered.count else {
            throw EvidenceChainError.invalidSummary("orderedCaptureIds 含重复记录")
        }
        let legacyCount = summary.legacyCount ?? 0
        guard legacyCount >= 0, legacyCount <= ordered.count else {
            throw EvidenceChainError.invalidSummary("legacyCount 越界")
        }
        guard ordered.count == summary.count else {
            throw EvidenceChainError.invalidSummary("条数与 orderedCaptureIds 数量不一致")
        }

        let captures = try context.fetch(FetchDescriptor<Capture>())
        var mediaById: [String: String] = [:]
        for capture in captures {
            mediaById[capture.id] = EvidenceChainMedia.mediaHash(of: capture)
        }

        let legacyIds = Array(ordered.prefix(legacyCount))
        let incrementalIds = Array(ordered.dropFirst(legacyCount))
        let records = legacyIds
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .map { EvidenceChainAnchorRecord(captureId: $0, mediaHash: mediaById[$0] ?? "") }
        let anchor = EvidenceChainHasher.anchorDigest(records: records)
        guard anchor == summary.anchor else {
            throw EvidenceChainError.invalidSummary("按恢复后的记录复算存量锚点与备份不一致")
        }

        var entries: [EvidenceChainEntry] = []
        var previous = anchor
        for (offset, captureId) in incrementalIds.enumerated() {
            let mediaHash = mediaById[captureId] ?? ""
            let chainHash = EvidenceChainHasher.chainHash(mediaHash: mediaHash, previousHash: previous)
            entries.append(
                EvidenceChainEntry(
                    sequence: offset + 1,
                    captureId: captureId,
                    mediaHash: mediaHash,
                    previousHash: previous,
                    chainHash: chainHash
                )
            )
            previous = chainHash
        }
        guard previous == summary.head else {
            throw EvidenceChainError.invalidSummary("按恢复后的记录复算链头与备份不一致")
        }

        let state = EvidenceChainState(
            anchor: anchor,
            anchorRecords: records,
            entries: entries,
            createdAt: summary.updatedAt,
            updatedAt: now
        )
        try saveState(state)
        return try loadState()
    }
}
