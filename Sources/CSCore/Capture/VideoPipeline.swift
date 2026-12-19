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
public struct VideoPipeline {

    private let store: FileStore
    private let crypto: FileCrypto
    private let thumbnailMaxEdge: Int

    public init(store: FileStore, crypto: FileCrypto, thumbnailMaxEdge: Int = 512) {
        self.store = store
        self.crypto = crypto
        self.thumbnailMaxEdge = thumbnailMaxEdge
    }

    @discardableResult
    public func persist(_ input: VideoInput, in context: ModelContext) throws -> VideoResult {
        let captureId = UUID().uuidString
        let photoId = UUID().uuidString

        // 1. 视频加密落盘（与照片同一套 FileStore / FileCrypto）
        let videoRelPath = "Videos/\(captureId).enc"
        try store.write(try crypto.encrypt(input.videoData), to: videoRelPath)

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

        // 4. 记录
        let capture = Capture(
            id: captureId,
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
            id: photoId,
            role: .video,
            originalPath: videoRelPath,
            watermarkedPath: "",
            originalHash: hash,
            thumbPath: thumbnailRelPath,
            durationSeconds: input.durationSeconds
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        let assets = [
            FileAsset(
                kind: .original,
                relPath: videoRelPath,
                isEncrypted: true,
                byteSize: input.videoData.count
            ),
            FileAsset(
                kind: .thumb,
                relPath: thumbnailRelPath,
                isEncrypted: false,
                byteSize: input.thumbnailJPEG.count
            ),
        ]
        for asset in assets {
            context.insert(asset)
            asset.photo = photo
        }

        return VideoResult(
            captureId: captureId,
            photoId: photoId,
            videoRelPath: videoRelPath,
            thumbnailRelPath: thumbnailRelPath,
            originalHash: hash
        )
    }
}
