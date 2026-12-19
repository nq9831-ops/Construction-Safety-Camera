import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import SwiftData
import UniformTypeIdentifiers

/// 拍摄流水线的输入。
///
/// `originalData` 是**已编码的原图字节**——真实链路里由
/// `AVCapturePhoto.fileDataRepresentation()` 给出。用编码后字节而非裸像素入参，
/// 是因为原图哈希必须对"最终落盘的那串字节"计算，事后才可复算比对。
public struct CaptureInput: Sendable {
    public var originalData: Data
    public var categoryId: String
    public var templateId: String?
    public var itemName: String
    public var projectId: String?
    public var siteId: String?
    /// 拍摄时工程名。烧录进像素，此后永不改写。
    public var projectNameSnapshot: String
    /// 拍摄时地点名。烧录进像素，此后永不改写。
    public var siteNameSnapshot: String
    public var capturedAt: Date
    public var lat: Double
    public var lng: Double
    public var addressCache: String?
    public var note: String?
    public var altitude: Double?
    public var heading: Double?
    public var weatherText: String?
    /// 拍摄时水平定位精度（米）。进 `Capture.locationAccuracy`，重烧时还原。
    public var locationAccuracy: Double?
    /// 定位小地图瓦片（PNG 字节）。烧进水印后随记录落库，重烧还原。
    public var mapTile: Data?
    public var photoRole: PhotoRole
    /// 水印字段，按绘制顺序。
    public var watermarkFields: [WatermarkField]
    public var watermarkLayout: WatermarkLayout
    /// 是否直接归档进台账。`false` = 先放进「待归档」，回头统一确认。
    public var isArchived: Bool
    /// 影像来源。相机照片/视频路默认 `.camera`；锁屏快拍、受控导入由调用方显式标。
    public var provenance: CaptureProvenance
    /// 隐患责任分包商 id。可空；隐患闭环（批次 B）派单时带上。
    public var subcontractorID: String?

    public init(
        originalData: Data,
        categoryId: String,
        templateId: String? = nil,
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
        locationAccuracy: Double? = nil,
        mapTile: Data? = nil,
        photoRole: PhotoRole = .cover,
        watermarkFields: [WatermarkField],
        watermarkLayout: WatermarkLayout = WatermarkLayout(),
        isArchived: Bool = true,
        provenance: CaptureProvenance = .camera,
        subcontractorID: String? = nil
    ) {
        self.originalData = originalData
        self.categoryId = categoryId
        self.templateId = templateId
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
        self.locationAccuracy = locationAccuracy
        self.mapTile = mapTile
        self.photoRole = photoRole
        self.watermarkFields = watermarkFields
        self.watermarkLayout = watermarkLayout
        self.isArchived = isArchived
        self.provenance = provenance
        self.subcontractorID = subcontractorID
    }
}

/// prepare 的产物：入库（`insert`）所需的全部值。
///
/// 刻意只携带值类型（id、相对路径、哈希、字节数），不持有实体引用：
/// prepare 可在任意执行器上跑，而 SwiftData 实体只能在主线程的 ModelContext 里创建。
public struct PreparedCapture: Sendable {
    public let captureId: String
    public let photoId: String
    public let originalRelPath: String
    public let watermarkedRelPath: String
    public let thumbnailRelPath: String
    /// 对 `originalData` 字节计算的 SHA-256（小写 hex）。
    public let originalHash: String
    /// 原图（编码后）字节数，入 `FileAsset(kind: .original).byteSize`。
    public let originalByteCount: Int
    /// 水印图字节数，入 `FileAsset(kind: .watermarked).byteSize`。
    public let watermarkedByteCount: Int
}

/// 流水线产物。既有落盘路径，也有已入库的实体，便于调用方与测试核对。
public struct CaptureResult: Sendable {
    public let captureId: String
    public let photoId: String
    public let originalRelPath: String
    public let watermarkedRelPath: String
    public let thumbnailRelPath: String
    /// 对 `originalData` 字节计算的 SHA-256（小写 hex）。
    public let originalHash: String
}

public enum CapturePipelineError: Error, Equatable {
    case undecodableOriginal
    case watermarkRenderFailed
    case encodeFailed
}

/// 拍摄流水线：原图字节 → 哈希 → 加密落盘 → 水印合成 → 加密落盘 → 缩略图 → 入库。
///
/// 刻意不依赖 AVFoundation 与 PhotosUI：相机采集留在 App 层，这里只处理
/// "已经拿到一张图之后要发生什么"。因此它能在 macOS 的 `swift test` 里被完整覆盖，
/// 不需要真机、不需要摄像头。
///
/// 全链路拆成两步，重活与主线程脱钩：
/// - `prepare`（`nonisolated`）：哈希、解码、加密落盘、水印渲染、缩略图落盘，
///   可在任意执行器调用，不接触 `ModelContext`；
/// - `insert`（主线程）：只做 SwiftData 插入与关系建立。
///
/// `run` 保留，语义等价于 prepare + insert，供「主线程一次跑完」的既有调用方使用。
@MainActor
public struct CapturePipeline {
    private let crypto: FileCrypto
    private let store: FileStore
    private let thumbnails: ThumbnailRenderer
    /// 缩略图根目录。与加密文件的 root 分开，因为缩略图放 `Caches/`（系统可回收），
    /// 加密文件放 `Documents/`（需备份保护）。
    private let thumbRootURL: URL

    public init(
        crypto: FileCrypto,
        store: FileStore,
        thumbnails: ThumbnailRenderer = ThumbnailRenderer(),
        thumbRootURL: URL
    ) {
        self.crypto = crypto
        self.store = store
        self.thumbnails = thumbnails
        self.thumbRootURL = thumbRootURL
    }

    /// 阶段一（重活）：哈希 → 解码 → 加密落盘（原图与水印图）→ 水印渲染 → 缩略图落盘。
    ///
    /// `nonisolated`、可在任意执行器调用（App 层把它放进后台任务，拍完界面不再冻结）。
    /// 返回值携带入库需要的全部字段，之后 `insert` 只需建实体、建关系。
    /// 中途失败会删除本次已写入的文件，不留悬空文件。
    public nonisolated func prepare(_ input: CaptureInput) throws -> PreparedCapture {
        var writtenPaths: [String] = []
        do {
            // 1. 哈希：对编码后字节计算，事后可从落盘文件复算
            let hash = SHA256.hash(data: input.originalData)
                .map { String(format: "%02x", $0) }
                .joined()

            // 2. 解密前的原图必须先可解码，否则水印无从合成。
            //    走 `ImageDecoder` 而不是裸 `CGImageSource`：后者不读 EXIF 方向，
            //    会把水印按歪的方向烧进像素（不可逆）。
            guard let image = ImageDecoder.decode(input.originalData) else {
                throw CapturePipelineError.undecodableOriginal
            }

            let captureId = UUID().uuidString
            let photoId = UUID().uuidString

            // 3. 原图加密落盘
            let originalRelPath = "Photos/original/\(captureId).enc"
            try store.write(try crypto.encrypt(input.originalData), to: originalRelPath)
            writtenPaths.append(originalRelPath)

            // 4. 水印合成（在原图副本上，原图不动）
            // 按画幅放大字号：`.photo` 预设出 4032×3024，11pt 的字铺在上面只占 0.27%，
            // 真机上就是一条糊线。渲染器刻意不做隐式缩放，所以在这里显式换算。
            let scaledLayout = input.watermarkLayout.scaledForImageWidth(CGFloat(image.width))
            // 防伪二维码：内容就是原图哈希——拿到成图的人可以扫码复算，验证底片未被改过。
            // 小地图瓦片转位图；转不开（坏 PNG）按「没有」处理，不阻断入库。
            let mapTileImage = input.mapTile.flatMap { ImageDecoder.decode($0) }
            let rendered = WatermarkRenderer.render(
                image: image,
                fields: input.watermarkFields,
                layout: scaledLayout,
                qrPayload: hash,
                mapTile: mapTileImage
            )
            guard let watermarkedData = try? thumbnails.fullSizeJPEGData(from: rendered) else {
                throw CapturePipelineError.encodeFailed
            }

            // 5. 水印图加密落盘
            let watermarkedRelPath = "Photos/watermarked/\(captureId).enc"
            try store.write(try crypto.encrypt(watermarkedData), to: watermarkedRelPath)
            writtenPaths.append(watermarkedRelPath)

            // 6. 缩略图：明文 JPEG，供台账滚动时直接解码，避免逐条解密
            guard let thumb = thumbnails.makeThumbnail(from: image) else {
                throw CapturePipelineError.watermarkRenderFailed
            }
            try thumbnails.writeJPEG(thumb, forPhotoId: photoId, rootURL: thumbRootURL)
            let thumbRelPath = try thumbnails.assetRelPath(forPhotoId: photoId)
            writtenPaths.append(thumbRelPath)

            return PreparedCapture(
                captureId: captureId,
                photoId: photoId,
                originalRelPath: originalRelPath,
                watermarkedRelPath: watermarkedRelPath,
                thumbnailRelPath: thumbRelPath,
                originalHash: hash,
                originalByteCount: input.originalData.count,
                watermarkedByteCount: watermarkedData.count
            )
        } catch {
            removeWrittenFiles(writtenPaths)
            throw error
        }
    }

    /// 阶段二（轻活，主线程）：把 prepare 的产物写入 `context`——只建实体、建关系，
    /// 不做任何 IO。ModelContext 不允许跨线程使用，这一步必须在主线程。
    /// 调用方负责 `context.save()`。
    @MainActor
    public func insert(_ prepared: PreparedCapture, input: CaptureInput, in context: ModelContext) -> CaptureResult {
        // 7. 入库：Capture 1:N Photo 1:N FileAsset
        let capture = Capture(
            id: prepared.captureId,
            projectId: input.projectId,
            siteId: input.siteId,
            categoryId: input.categoryId,
            templateId: input.templateId,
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
            locationAccuracy: input.locationAccuracy,
            mapTileData: input.mapTile,
            isArchived: input.isArchived,
            provenance: input.provenance,
            subcontractorID: input.subcontractorID
        )
        let photo = Photo(
            id: prepared.photoId,
            role: input.photoRole,
            originalPath: prepared.originalRelPath,
            watermarkedPath: prepared.watermarkedRelPath,
            originalHash: prepared.originalHash,
            thumbPath: prepared.thumbnailRelPath
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        let assets = [
            FileAsset(kind: .original, relPath: prepared.originalRelPath,
                      isEncrypted: true, byteSize: prepared.originalByteCount),
            FileAsset(kind: .watermarked, relPath: prepared.watermarkedRelPath,
                      isEncrypted: true, byteSize: prepared.watermarkedByteCount),
            FileAsset(kind: .thumb, relPath: prepared.thumbnailRelPath,
                      isEncrypted: false, byteSize: 0),
        ]
        for asset in assets {
            context.insert(asset)
            asset.photo = photo
        }

        return CaptureResult(
            captureId: prepared.captureId,
            photoId: prepared.photoId,
            originalRelPath: prepared.originalRelPath,
            watermarkedRelPath: prepared.watermarkedRelPath,
            thumbnailRelPath: prepared.thumbnailRelPath,
            originalHash: prepared.originalHash
        )
    }

    /// 执行全链路并写入 `context`。语义等价于 `prepare` + `insert`，
    /// 保留给「主线程一次跑完」的既有调用方与测试。调用方负责 `context.save()`。
    public func run(_ input: CaptureInput, in context: ModelContext) throws -> CaptureResult {
        let prepared = try prepare(input)
        return insert(prepared, input: input, in: context)
    }

    /// prepare 中途失败：把本次已落盘的文件删干净，不留悬空文件——
    /// 记录没建成，文件留在盘上既占空间，也逃不过「下次拍摄会不会引用到半成品」的怀疑。
    /// 删除失败不掩盖原错误（原错误才是调用方要拿去展示的），尽力清理即可。
    nonisolated private func removeWrittenFiles(_ relPaths: [String]) {
        for path in relPaths {
            if path.hasPrefix(ThumbnailRenderer.assetRoot + "/") {
                // 缩略图不在 FileStore 根下，落盘根是 `Caches/`（thumbRootURL）。
                try? FileManager.default.removeItem(
                    at: thumbRootURL.appendingPathComponent(
                        ThumbnailRenderer.storagePath(fromAssetRelPath: path)
                    )
                )
            } else {
                try? store.delete(relativePath: path)
            }
        }
    }
}
