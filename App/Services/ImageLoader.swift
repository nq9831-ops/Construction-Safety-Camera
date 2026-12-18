import CSCore
import Foundation
import UIKit

/// 解密读取链路：数据库里的相对路径 → 密文文件 → AES-GCM 解密 → 解码 → 内存图像/字节。
///
/// 隔离设计的理由：`Photo` 是 SwiftData `@Model`，不是 Sendable，绝不能带着跨隔离边界
/// 去后台（跨线程访问未隔离的模型随时可能 fault）。所以每个入口先在主线程把需要的
/// **纯值**（id、路径字符串）摘出来，再交给 nonisolated 链路去读文件、解密、解码，
/// 最后只把不可变的 `Data` / `CGImage` 带回主线程——模型对象一次都不过界。
///
/// 缓存分两层的理由：解码后的位图（4032×3024 约 48 MB）和密文解出的字节（约 4 MB）
/// 体积差一个数量级，共用一个缓存会互相挤兑。整图链路只缓存位图（展示是高频操作），
/// `jpegData` 走字节缓存（分享/导出是低频操作）；视频**故意不进内存缓存**——
/// 一段巡检视频几十上百 MB，驻留一次就把照片缓存全部挤掉，宁可每次重解。
@MainActor
final class ImageLoader {

    private let crypto: FileCrypto
    private let store: FileStore
    /// 明文缩略图缓存根（`Caches` 目录）。缩略图按约定不加密落盘：
    /// 可被系统随时回收的预览图，加密只增加解密开销，防篡改由原图与水印图的哈希承担。
    private let thumbRoot: URL

    /// 解码后的整图缓存。键 `"<photoId>#<variant>"`，cost 按位图字节数计。
    private let decodedCache = NSCache<NSString, CGImage>()
    /// 解密后的原始字节缓存（`jpegData` 用）。键在整图键的基础上加 `#bytes`。
    private let bytesCache = NSCache<NSString, NSData>()
    /// 缩略图的内存缓存。512px 的 JPEG 解码约 1 MB，留 300 张足够图库一屏来回滚动。
    private let thumbnailCache = NSCache<NSString, UIImage>()

    // MARK: - 生命周期

    /// - Parameters:
    ///   - crypto: AES-GCM 解密器，与落盘时的加密器必须同一把密钥。
    ///   - store: 沙盒文件存取器，根目录与拍摄落盘时一致。
    ///   - thumbRoot: 明文缩略图缓存根目录（系统的 `Caches` 目录）。
    init(crypto: FileCrypto, store: FileStore, thumbRoot: URL) {
        self.crypto = crypto
        self.store = store
        self.thumbRoot = thumbRoot
        // 上限取「够用但压不垮内存」：详情页一次只看一张大图，4 张位图（约 192 MB
        // 峰值）已远超需求；NSCache 在系统内存吃紧时会自动逐出，这只是常态上限。
        decodedCache.countLimit = 4
        decodedCache.totalCostLimit = 128 * 1024 * 1024
        bytesCache.countLimit = 8
        bytesCache.totalCostLimit = 64 * 1024 * 1024
        thumbnailCache.countLimit = 300
    }

    // MARK: - 缩略图

    /// 明文缩略图（同步读、不解密）。
    ///
    /// `thumbPath` 落库形态是 `Caches/thumbs/<id>@<maxEdge>.jpg`，先经
    /// `ThumbnailRenderer.storagePath(fromAssetRelPath:)` 还原成相对缓存根的
    /// `thumbs/...` 再拼接——前缀知识只归 `ThumbnailRenderer` 所有，这里不自己剥。
    /// 列表滚动对缩略图的诉求是「立刻有」，同步读一张 512px JPEG 开销可忽略；
    /// 缓存文件被系统回收时返回 nil，调用方回落到占位图。
    func thumbnail(for photo: Photo) -> UIImage? {
        guard let thumbPath = photo.thumbPath, !thumbPath.isEmpty else { return nil }
        // 网格滚动时同一个格子会被反复取图：内存里留一份解码结果，磁盘只读一次。
        if let cached = thumbnailCache.object(forKey: photo.id as NSString) { return cached }
        let relative = ThumbnailRenderer.storagePath(fromAssetRelPath: thumbPath)
        let url = thumbRoot.appendingPathComponent(relative)
        // 走 ImageDecoder 而不是 UIImage(contentsOf:)：缓存若来自旧版本（未做方向
        // 归一化），解码时重新烘焙一次 EXIF 方向能把存量一起救回来。
        guard let cgImage = ImageDecoder.decode(contentsOf: url) else { return nil }
        let image = UIImage(cgImage: cgImage)
        thumbnailCache.setObject(image, forKey: photo.id as NSString, cost: cgImage.width * cgImage.height * 4)
        return image
    }

    // MARK: - 整图

    /// 解密并解码整图。`watermarked == false` 取原图，`true` 取水印成品。
    /// 读取、解密、解码全部在后台，主线程只摘路径与收结果。
    func fullImage(for photo: Photo, watermarked: Bool) async -> UIImage? {
        guard let cgImage = await cgImage(for: photo, watermarked: watermarked) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// 解密并解码整图为 `CGImage`。命中 NSCache 时零 IO。
    func cgImage(for photo: Photo, watermarked: Bool) async -> CGImage? {
        // 主线程先摘纯值：Photo 是 SwiftData 模型，不过隔离边界。
        let relPath = watermarked ? photo.watermarkedPath : photo.originalPath
        guard !relPath.isEmpty else { return nil }
        let photoId = photo.id

        let key = Self.cacheKey(photoId: photoId, watermarked: watermarked)
        if let cached = decodedCache.object(forKey: key as NSString) { return cached }

        guard let data = await decryptedData(photoId: photoId, relPath: relPath, watermarked: watermarked),
              let image = await Self.decodeImage(data) else {
            return nil
        }
        decodedCache.setObject(
            image,
            forKey: key as NSString,
            cost: image.width * image.height * 4
        )
        return image
    }

    /// 解密后的整图字节（分享 / 存相册 / 导出用），不解码。
    func jpegData(for photo: Photo, watermarked: Bool) async -> Data? {
        let relPath = watermarked ? photo.watermarkedPath : photo.originalPath
        guard !relPath.isEmpty else { return nil }
        return await decryptedData(photoId: photo.id, relPath: relPath, watermarked: watermarked)
    }

    /// 解密后的视频字节。视频不进内存缓存（见类注释），每次现解。
    ///
    /// - Parameter watermarked: `true`（默认）优先取烧好水印的版本——播放、分享、
    ///   存相册、导出给出去的都是带水印版；还没有（后台烧录未完成）时退回原始片。
    ///   烧录器自己重烧时要传 `false` 拿无水印源片。
    func videoData(for photo: Photo, watermarked: Bool = true) async -> Data? {
        let relPath: String
        if watermarked, !photo.watermarkedPath.isEmpty {
            relPath = photo.watermarkedPath
        } else {
            relPath = photo.originalPath
        }
        guard !relPath.isEmpty else { return nil }
        return await Self.loadDecryptedData(store: store, crypto: crypto, relPath: relPath)
    }

    /// 清空内存缓存（整图、字节、缩略图）。缩略图文件在磁盘上，不受影响。
    /// 重烧水印、替换文件之后要调一次，否则界面会继续显示旧的缩略图。
    func clearCache() {
        decodedCache.removeAllObjects()
        bytesCache.removeAllObjects()
        thumbnailCache.removeAllObjects()
    }

    // MARK: - 私有：缓存与后台链路

    private static func cacheKey(photoId: String, watermarked: Bool) -> String {
        "\(photoId)#\(watermarked ? "wm" : "orig")"
    }

    /// 解密字节，带 NSCache。字节缓存只服务照片（jpegData 与整图链路共用，
    /// 分享页先要字节后要大图时不必解两遍密）。
    private func decryptedData(photoId: String, relPath: String, watermarked: Bool) async -> Data? {
        let key = Self.cacheKey(photoId: photoId, watermarked: watermarked) + "#bytes"
        if let cached = bytesCache.object(forKey: key as NSString) { return cached as Data }
        guard let plain = await Self.loadDecryptedData(store: store, crypto: crypto, relPath: relPath) else {
            return nil
        }
        bytesCache.setObject(plain as NSData, forKey: key as NSString, cost: plain.count)
        return plain
    }

    /// 读文件 → 解密。nonisolated async：函数体运行在全局并发执行器上，不占主线程；
    /// 入参全是 Sendable 纯值（FileStore / FileCrypto 是 Sendable 结构体，String / Data 同理）。
    private nonisolated static func loadDecryptedData(
        store: FileStore,
        crypto: FileCrypto,
        relPath: String
    ) async -> Data? {
        guard !relPath.isEmpty else { return nil }
        guard let cipher = try? store.read(relPath: relPath) else { return nil }
        // 解密失败（密钥不符、文件被篡改）与文件缺失同样对待：返回 nil，
        // 调用方按「没有图」降级，取证场景不该弹出「文件损坏」惊扰拍摄。
        return try? crypto.decrypt(cipher)
    }

    /// ImageIO 解码（含 EXIF 方向烘焙）。nonisolated async，同上跑在后台。
    private nonisolated static func decodeImage(_ data: Data) async -> CGImage? {
        ImageDecoder.decode(data)
    }
}
