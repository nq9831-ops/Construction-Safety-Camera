import Foundation

// MARK: - 设置项（UserDefaults，与 TimeSync 同约定）

/// 可信时间戳的用户设置与默认值。
///
/// 默认对接公开测试服务 FreeTSA，仅用于联调流程；正式商用/司法认可 TSA 服务
/// 需商务询价后替换地址（设置页可改）。
public enum EvidenceTimestampSettings {
    public static let enabledKey = "csc.tsa.enabled"
    public static let urlKey = "csc.tsa.url"
    /// 内置默认 TSA 地址（公开测试服务，仅供联调，非司法认可）。
    public static let defaultTSAURLString = "https://freetsa.org/tsr"
    public static let disclaimer = "默认对接公开测试服务（FreeTSA），仅供联调验证流程，不构成司法认可的可信时间戳；正式商用 TSA 服务待商务询价后替换。"

    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }

    public static func configuredURLString(defaults: UserDefaults = .standard) -> String {
        let raw = defaults.string(forKey: urlKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? defaultTSAURLString : raw
    }

    public static func configuredURL(defaults: UserDefaults = .standard) -> URL? {
        URL(string: configuredURLString(defaults: defaults))
    }
}

// MARK: - 队列模型

public enum TimestampQueueError: Error, Equatable, LocalizedError {
    case invalidHash(String)
    case alreadyCompleted(String)
    case unsupportedVersion(Int)
    case corrupted(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHash:
            return "哈希值应为 64 位十六进制 SHA-256"
        case .alreadyCompleted:
            return "该哈希已有时间戳回执"
        case .unsupportedVersion(let version):
            return "时间戳队列版本 \(version) 不受支持"
        case .corrupted(let detail):
            return "时间戳队列文件损坏：\(detail)"
        }
    }
}

/// 待提交（无网排队）的一条时间戳请求。
public struct TimestampQueueEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// 64 位小写 hex（待签名哈希，通常为证据链头）。
    public var hashHex: String
    /// 备注标签（如 "chain-head" 或记录 id）。
    public var label: String?
    public var createdAt: Date
    public var attempts: Int
    public var lastAttemptAt: Date?
    public var lastError: String?

    public init(
        id: String = UUID().uuidString,
        hashHex: String,
        label: String? = nil,
        createdAt: Date,
        attempts: Int = 0,
        lastAttemptAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.id = id
        self.hashHex = hashHex
        self.label = label
        self.createdAt = createdAt
        self.attempts = attempts
        self.lastAttemptAt = lastAttemptAt
        self.lastError = lastError
    }
}

/// 已取得的时间戳回执（持久化保存）。
public struct TimestampReceipt: Codable, Equatable, Sendable {
    public var hashHex: String
    public var label: String?
    public var genTime: Date
    public var tsaURL: String
    /// 原始 TimeStampToken（CMS ContentInfo DER）的 base64。
    public var tokenBase64: String
    public var serialHex: String?
    public var submittedAt: Date

    public init(
        hashHex: String,
        label: String? = nil,
        genTime: Date,
        tsaURL: String,
        tokenBase64: String,
        serialHex: String? = nil,
        submittedAt: Date
    ) {
        self.hashHex = hashHex
        self.label = label
        self.genTime = genTime
        self.tsaURL = tsaURL
        self.tokenBase64 = tokenBase64
        self.serialHex = serialHex
        self.submittedAt = submittedAt
    }
}

/// 持久化队列文件内容（`Evidence/tsa-queue.json`）。
public struct TimestampQueue: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var pending: [TimestampQueueEntry]
    public var receipts: [TimestampReceipt]

    public init(
        version: Int = TimestampQueue.currentVersion,
        pending: [TimestampQueueEntry] = [],
        receipts: [TimestampReceipt] = []
    ) {
        self.version = version
        self.pending = pending
        self.receipts = receipts
    }
}

/// 队列状态摘要（设置页展示用）。
public struct TimestampQueueStatus: Equatable, Sendable {
    public var pendingCount: Int
    public var receiptCount: Int
    public var oldestPendingAt: Date?
    public var latestReceipt: TimestampReceipt?
    public var lastPendingError: String?

    public init(
        pendingCount: Int = 0,
        receiptCount: Int = 0,
        oldestPendingAt: Date? = nil,
        latestReceipt: TimestampReceipt? = nil,
        lastPendingError: String? = nil
    ) {
        self.pendingCount = pendingCount
        self.receiptCount = receiptCount
        self.oldestPendingAt = oldestPendingAt
        self.latestReceipt = latestReceipt
        self.lastPendingError = lastPendingError
    }
}

// MARK: - 队列持久化

/// 时间戳队列的持久化存储（走 `FileStore` 原子落盘，iOS 排除 iCloud 备份 + complete 文件保护）。
public struct TimestampQueueStore: Sendable {

    public static let relPath = "Evidence/tsa-queue.json"

    public let store: FileStore

    public init(store: FileStore) {
        self.store = store
    }

    /// 读取队列；文件不存在时返回空队列。
    public func load() throws -> TimestampQueue {
        let data: Data
        do {
            data = try store.read(relPath: Self.relPath)
        } catch FileStoreError.fileNotFound {
            return TimestampQueue()
        } catch {
            throw TimestampQueueError.corrupted("读取失败：\(error.localizedDescription)")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let queue = try decoder.decode(TimestampQueue.self, from: data)
            guard queue.version == TimestampQueue.currentVersion else {
                throw TimestampQueueError.unsupportedVersion(queue.version)
            }
            return queue
        } catch let error as TimestampQueueError {
            throw error
        } catch {
            throw TimestampQueueError.corrupted("无法解析：\(error.localizedDescription)")
        }
    }

    /// 保存队列（自动重写版本号、整秒时间、原子替换）。
    public func save(_ queue: TimestampQueue) throws {
        var copy = queue
        copy.version = TimestampQueue.currentVersion
        for index in copy.pending.indices {
            copy.pending[index].createdAt = Self.wholeSeconds(copy.pending[index].createdAt)
            if let attempted = copy.pending[index].lastAttemptAt {
                copy.pending[index].lastAttemptAt = Self.wholeSeconds(attempted)
            }
        }
        for index in copy.receipts.indices {
            copy.receipts[index].genTime = Self.wholeSeconds(copy.receipts[index].genTime)
            copy.receipts[index].submittedAt = Self.wholeSeconds(copy.receipts[index].submittedAt)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(copy)
        try store.write(data, to: Self.relPath)
        #if os(iOS)
        let target = store.root.appendingPathComponent(Self.relPath)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: target.path
        )
        #endif
    }

    /// 入队一个待签名哈希。同哈希已在队列中直接返回已有条目；已有回执则报错。
    @discardableResult
    public func enqueue(
        hashHex: String,
        label: String? = nil,
        now: Date = .now
    ) throws -> TimestampQueueEntry {
        let normalized = hashHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard EvidenceChainHasher.isValidHash(normalized) else {
            throw TimestampQueueError.invalidHash(hashHex)
        }
        var queue = try load()
        if let existing = queue.pending.first(where: { $0.hashHex == normalized }) {
            return existing
        }
        if queue.receipts.contains(where: { $0.hashHex == normalized }) {
            throw TimestampQueueError.alreadyCompleted(normalized)
        }
        let entry = TimestampQueueEntry(
            hashHex: normalized,
            label: label,
            createdAt: Self.wholeSeconds(now)
        )
        queue.pending.append(entry)
        try save(queue)
        return entry
    }

    public func status() throws -> TimestampQueueStatus {
        let queue = try load()
        return TimestampQueueStatus(
            pendingCount: queue.pending.count,
            receiptCount: queue.receipts.count,
            oldestPendingAt: queue.pending.map(\.createdAt).min(),
            latestReceipt: queue.receipts.max(by: { $0.genTime < $1.genTime }),
            lastPendingError: queue.pending.compactMap(\.lastError).last
        )
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

// MARK: - 批量补交

/// 一轮补交的结果。
public struct TimestampBatchResult: Equatable, Sendable {
    public var submitted: [TimestampReceipt]
    public var failed: [TimestampQueueEntry]
    public var remainingPending: Int
    public var lastError: String?

    public init(
        submitted: [TimestampReceipt] = [],
        failed: [TimestampQueueEntry] = [],
        remainingPending: Int = 0,
        lastError: String? = nil
    ) {
        self.submitted = submitted
        self.failed = failed
        self.remainingPending = remainingPending
        self.lastError = lastError
    }
}

/// 无网排队、有网补交：把队列里的待签哈希逐个提交 RFC 3161 服务。
public struct TimestampQueueService: Sendable {

    public let queueStore: TimestampQueueStore
    public let client: RFC3161Client

    public init(queueStore: TimestampQueueStore, client: RFC3161Client = RFC3161Client()) {
        self.queueStore = queueStore
        self.client = client
    }

    public init(store: FileStore, client: RFC3161Client = RFC3161Client()) {
        self.queueStore = TimestampQueueStore(store: store)
        self.client = client
    }

    /// 依次提交待办条目：成功移入回执，失败保留在待办并记录错误与尝试次数。
    /// 单条失败不阻断其余条目。
    @discardableResult
    public func processPending(
        tsaURL: URL,
        now: Date = .now,
        maxCount: Int? = nil
    ) async -> TimestampBatchResult {
        let stamp = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        var queue: TimestampQueue
        do {
            queue = try queueStore.load()
        } catch {
            return TimestampBatchResult(
                remainingPending: 0,
                lastError: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }

        let limit = maxCount.map { max(0, $0) } ?? queue.pending.count
        let batch = Array(queue.pending.prefix(limit))
        var submitted: [TimestampReceipt] = []
        var failed: [TimestampQueueEntry] = []
        var lastError: String?

        for entry in batch {
            guard let hash = EvidenceHex.decode(entry.hashHex), hash.count == 32 else {
                let message = TimestampQueueError.invalidHash(entry.hashHex).errorDescription ?? "哈希无效"
                if let index = queue.pending.firstIndex(where: { $0.id == entry.id }) {
                    queue.pending[index].attempts += 1
                    queue.pending[index].lastAttemptAt = stamp
                    queue.pending[index].lastError = message
                    failed.append(queue.pending[index])
                }
                lastError = message
                try? queueStore.save(queue)
                continue
            }
            do {
                let response = try await client.requestTimestamp(hash: hash, tsaURL: tsaURL)
                guard let genTime = response.genTime else {
                    throw RFC3161Error.missingGenTime
                }
                let receipt = TimestampReceipt(
                    hashHex: entry.hashHex,
                    label: entry.label,
                    genTime: genTime,
                    tsaURL: tsaURL.absoluteString,
                    tokenBase64: response.tokenDER?.base64EncodedString() ?? "",
                    serialHex: response.serialNumber.map { EvidenceHex.encode($0) },
                    submittedAt: stamp
                )
                queue.pending.removeAll { $0.id == entry.id }
                queue.receipts.append(receipt)
                submitted.append(receipt)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let index = queue.pending.firstIndex(where: { $0.id == entry.id }) {
                    queue.pending[index].attempts += 1
                    queue.pending[index].lastAttemptAt = stamp
                    queue.pending[index].lastError = message
                    failed.append(queue.pending[index])
                }
                lastError = message
            }
            do {
                try queueStore.save(queue)
            } catch {
                lastError = "保存时间戳队列失败：\(error.localizedDescription)"
            }
        }

        return TimestampBatchResult(
            submitted: submitted,
            failed: failed,
            remainingPending: queue.pending.count,
            lastError: lastError
        )
    }
}
