import Foundation
import SwiftData
import CryptoKit

/// 一段视频的入库输入。
///
/// 与 `CaptureInput` 的差别：没有水印字段（视频不做像素级烧录），
/// 缩略图由调用方生成后传进来——`CSCore` 不依赖 AVFoundation，
/// 取首帧是 App 层的活。
public struct VideoInput: Sendable {
    public var videoData: Data
    public var thumbnailJPEG: Data
    public var durationSeconds: Double
    public var categoryId: String
    public var itemName: String
    public var projectId: String?
    public var siteId: String?
    public var projectNameSnapshot: String
    public var siteNameSnapshot: String
    public var capturedAt: Date
    public var lat: Double
    public var lng: Double
    public var addressCache: String?
    public var note: String?
    public var altitude: Double?
    public var heading: Double?
    public var weatherText: String?
    /// 是否直接归档进台账。`false` = 放进「待归档」。
    public var isArchived: Bool
    /// 影像来源。视频同样出自相机链路，默认 `.camera`。
    public var provenance: CaptureProvenance
    /// 隐患责任分包商 id。可空。
    public var subcontractorID: String?

    public init(
        videoData: Data,
        thumbnailJPEG: Data,
        durationSeconds: Double,
        categoryId: String,
        itemName: String,
        projectId: String? = nil,
        siteId: String? = nil,
        projectNameSnapshot: String,
        siteNameSnapshot: String,
        capturedAt: Date = .now,
        lat: Double,
        lng: Double,
        addressCache: String? = nil,
        note: String? = nil,
        altitude: Double? = nil,
        heading: Double? = nil,
        weatherText: String? = nil,
        isArchived: Bool = true,
        provenance: CaptureProvenance = .camera,
        subcontractorID: String? = nil
    ) {
        self.videoData = videoData
        self.thumbnailJPEG = thumbnailJPEG
        self.durationSeconds = durationSeconds
        self.categoryId = categoryId
        self.itemName = itemName
        self.projectId = projectId
        self.siteId = siteId
        self.projectNameSnapshot = projectNameSnapshot
        self.siteNameSnapshot = siteNameSnapshot
        self.capturedAt = capturedAt
        self.lat = lat
        self.lng = lng
        self.addressCache = addressCache
        self.note = note
        self.altitude = altitude
        self.heading = heading
        self.weatherText = weatherText
        self.isArchived = isArchived
        self.provenance = provenance
        self.subcontractorID = subcontractorID
    }
}

/// 视频落盘结果。
public struct VideoResult: Sendable {
    public let captureId: String
    public let photoId: String
    public let videoRelPath: String
    public let thumbnailRelPath: String
    public let originalHash: String
}

/// 视频入库管线：加密落盘 → 建记录 → 写缩略图。
///
/// 与 `CapturePipeline` 共用同一套契约（`FileStore` 相对路径、AES-GCM 密文、
/// 哈希对**编码后字节**算、缩略图明文落 Caches），差别只有两点：
/// 没有水印图（`watermarkedPath` 留空），多一个时长。
///
/// 为什么不复用 `CapturePipeline`：那条路径的每一步都围着「原图 → 解码 →
/// 合成水印 → 重新编码」转，视频没有这一段；硬塞进去会让两个管线的分支互相污染。
///
/// 与 `CapturePipeline` 同样拆成两段式、重活与主线程脱钩：`prepare`（`nonisolated`）
/// 做加密落盘与哈希，不接触 `ModelContext`；`insert`（`@MainActor`）只建实体、建关系。
/// `persist` 保留，语义等价于 `prepare` + `insert`，供「主线程一次跑完」的既有调用方使用。
public struct VideoPipeline: Sendable {

    private let store: FileStore
    private let crypto: FileCrypto
    private let thumbnailMaxEdge: Int

    public init(store: FileStore, crypto: FileCrypto, thumbnailMaxEdge: Int = 512) {
        self.store = store
        self.crypto = crypto
        self.thumbnailMaxEdge = thumbnailMaxEdge
    }

    /// 阶段一（重活）：加密落盘、写缩略图、算哈希。`nonisolated`，可在后台执行器调用，
    /// 不触碰 `ModelContext`——视频文件通常比照片大得多，加密耗时更长，不该堵主线程。
    /// 中途失败会清理本次已写入的文件，不留悬空文件（与 `CapturePipeline.prepare` 一致）。
    public nonisolated func prepare(_ input: VideoInput) throws -> PreparedVideo {
        let captureId = UUID().uuidString
        let photoId = UUID().uuidString
        var writtenPaths: [String] = []
        do {
            // 1. 视频加密落盘（与照片同一套 FileStore / FileCrypto）
            let videoRelPath = "Videos/\(captureId).enc"
            try store.write(try crypto.encrypt(input.videoData), to: videoRelPath)
            writtenPaths.append(videoRelPath)

            // 2. 缩略图：明文 JPEG，落 Caches/thumbs，供台账滚动时直接解码
            let thumbnailRelPath = try ThumbnailRenderer.assetRelPath(
                forPhotoId: photoId,
                maxEdge: thumbnailMaxEdge
            )
            let storageRel = ThumbnailRenderer.storagePath(fromAssetRelPath: thumbnailRelPath)
            let thumbURL = URL.cachesDirectory.appendingPathComponent(storageRel)
            try FileManager.default.createDirectory(
                at: thumbURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try input.thumbnailJPEG.write(to: thumbURL, options: .atomic)

            // 3. 哈希对编码后字节算——事后补算没有证明力
            let hash = SHA256.hash(data: input.videoData)
                .map { String(format: "%02x", $0) }
                .joined()

            return PreparedVideo(
                captureId: captureId,
                photoId: photoId,
                videoRelPath: videoRelPath,
                thumbnailRelPath: thumbnailRelPath,
                originalHash: hash,
                videoByteCount: input.videoData.count,
                thumbnailByteCount: input.thumbnailJPEG.count
            )
        } catch {
            removeWrittenFiles(writtenPaths)
            throw error
        }
    }

    /// 阶段二（轻活，主线程）：只建实体、建关系，不做任何 IO。`ModelContext` 不允许
    /// 跨线程使用，这一步必须在主线程——语义与 `CapturePipeline.insert` 完全对齐。
    @MainActor
    public func insert(_ prepared: PreparedVideo, input: VideoInput, in context: ModelContext) -> VideoResult {
        let capture = Capture(
            id: prepared.captureId,
            projectId: input.projectId,
            siteId: input.siteId,
            categoryId: input.categoryId,
            itemName: input.itemName,
            projectNameSnapshot: input.projectNameSnapshot,
            siteNameSnapshot: input.siteNameSnapshot,
            capturedAt: input.capturedAt,
            lat: input.lat,
            lng: input.lng,
            addressCache: input.addressCache,
            note: input.note,
            altitude: input.altitude,
            heading: input.heading,
            weatherText: input.weatherText,
            isArchived: input.isArchived,
            provenance: input.provenance,
            subcontractorID: input.subcontractorID
        )
        let photo = Photo(
            id: prepared.photoId,
            role: .video,
            originalPath: prepared.videoRelPath,
            watermarkedPath: "",
            originalHash: prepared.originalHash,
            thumbPath: prepared.thumbnailRelPath,
            durationSeconds: input.durationSeconds
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        let assets = [
            FileAsset(
                kind: .original,
                relPath: prepared.videoRelPath,
                isEncrypted: true,
                byteSize: prepared.videoByteCount
            ),
            FileAsset(
                kind: .thumb,
                relPath: prepared.thumbnailRelPath,
                isEncrypted: false,
                byteSize: prepared.thumbnailByteCount
            ),
        ]
        for asset in assets {
            context.insert(asset)
            asset.photo = photo
        }

        return VideoResult(
            captureId: prepared.captureId,
            photoId: prepared.photoId,
            videoRelPath: prepared.videoRelPath,
            thumbnailRelPath: prepared.thumbnailRelPath,
            originalHash: prepared.originalHash
        )
    }

    /// 执行全链路并写入 `context`。语义等价于 `prepare` + `insert`，保留给
    /// 「主线程一次跑完」的既有调用方（`AppEnvironment`、测试）；调用方负责 `context.save()`。
    @discardableResult
    @MainActor
    public func persist(_ input: VideoInput, in context: ModelContext) throws -> VideoResult {
        let prepared = try prepare(input)
        return insert(prepared, input: input, in: context)
    }

    /// prepare 中途失败：把本次已落盘的文件删干净，不留悬空文件
    /// （与 `CapturePipeline.removeWrittenFiles` 同一套逻辑：缩略图落在 Caches，
    /// 加密原件落在 `store` 根下，两边路径前缀不同，分别删）。
    nonisolated private func removeWrittenFiles(_ relPaths: [String]) {
        for path in relPaths {
            try? store.delete(relativePath: path)
        }
    }
}

/// `prepare` 的产物：入库（`insert`）所需的全部值类型字段，不持有实体引用——
/// `prepare` 可在任意执行器上跑，而 SwiftData 实体只能在主线程的 `ModelContext` 里创建。
public struct PreparedVideo: Sendable {
    public let captureId: String
    public let photoId: String
    public let videoRelPath: String
    public let thumbnailRelPath: String
    public let originalHash: String
    public let videoByteCount: Int
    public let thumbnailByteCount: Int
}
