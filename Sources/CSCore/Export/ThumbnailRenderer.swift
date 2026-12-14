import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 缩略图生成与缓存访问错误。
public enum ThumbnailError: Error, Equatable {
    /// 照片标识为空或含路径分隔符 / 越界段，不能当作缓存文件名使用。
    case invalidPhotoId(String)
    /// 像素降采样失败：位图上下文创建不出来，通常意味着原图色彩空间不受支持。
    case renderFailed(width: Int, height: Int)
    /// JPEG 编码失败。
    case encodingFailed
    /// 写缓存失败（目录不可写、磁盘满等）。
    case writeFailed(String)
}

/// 台账缩略图渲染器：等比降采样 + JPEG 编码 + 缓存落盘/命中。
///
/// 放在 `Export/` 是按其职责定义「PDF / 图片」——缩略图是图片产物，不是加密或存储能力。
/// 本类型只认 `CGImage` 与 `URL`，不依赖水印管线、加密层、文件层任何符号：
///
/// - 输入像素由调用方准备（水印图渲染结果，或 `Photo.watermarkedPath` 解密后的像素）；
/// - 缓存根由调用方注入，语义与文件层一致：**注入根目录 + 相对路径**，业务层不接触沙盒绝对路径；
/// - 缩略图若需落成密文，调用方拿到 `jpegData(from:)` 后自行走加密层，本类型不参与。
///
/// 「可系统回收」由目录位置保证：调用方应把 `rootURL` 取为系统的 `Library/Caches` 目录，
/// 系统在磁盘吃紧时可直接清理；缩略图丢失只影响列表滚动流畅度，不影响原图与台账。
public struct ThumbnailRenderer: Sendable {

    /// 缓存子目录名，挂在注入的 `rootURL` 之下：`<rootURL>/thumbs/`。
    public static let directoryName = "thumbs"

    /// 落库相对路径的公共前缀，与 `FileAsset.relPath` 既有形态保持一致（`Caches/thumbs/...`）。
    public static let assetRoot = "Caches"

    /// 默认长边上限（像素）：512 足够 3x 屏列表行高，且体积可控。
    public static let defaultMaxEdge = 512

    /// 长边上限（像素）。构造时夹到 ≥ 1，0 与负值不产生空图。
    public let maxEdge: Int

    public init(maxEdge: Int = ThumbnailRenderer.defaultMaxEdge) {
        self.maxEdge = max(1, maxEdge)
    }

    // MARK: - 像素：等比降采样

    /// 按本实例的长边上限降采样。
    public func makeThumbnail(from image: CGImage) -> CGImage? {
        makeThumbnail(from: image, maxEdge: maxEdge)
    }

    /// 降采样到「长边不超过 `limit`、宽高比不变」，不放大。
    ///
    /// 长边已在 `limit` 以内时直接返回原图：列表要的是「够小且够快」，
    /// 把 120px 的图重绘到 120px 只是白花一次内存拷贝。
    public func makeThumbnail(from image: CGImage, maxEdge limit: Int) -> CGImage? {
        let limit = max(1, limit)
        let longEdge = max(image.width, image.height)
        guard longEdge > limit else { return image }

        let scale = CGFloat(limit) / CGFloat(longEdge)
        // 夹到 [1, limit]：短边按比例取整后不会越界，也不会缩成 0（极端细长图）。
        let width = max(1, min(limit, Int((CGFloat(image.width) * scale).rounded())))
        let height = max(1, min(limit, Int((CGFloat(image.height) * scale).rounded())))

        let colorSpace = Self.bitmapColorSpace(for: image)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high

        // JPEG 没有 alpha 通道，透明区域会被编码成黑底；先铺白底避免暗边。
        if let white = CGColor(
            colorSpace: colorSpace,
            components: [CGFloat](repeating: 1, count: colorSpace.numberOfComponents + 1)
        ) {
            context.setFillColor(white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// 位图上下文用的色彩空间：RGB 原图沿用原空间（保住 P3 之类的广色域），
    /// 灰度 / 索引 / CMYK 一律退到设备 RGB，否则 premultipliedLast 上下文建不出来。
    private static func bitmapColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace,
           space.model == .rgb,
           (3...4).contains(space.numberOfComponents) {
            return space
        }
        return CGColorSpaceCreateDeviceRGB()
    }

    // MARK: - 编码

    /// 按原尺寸编码为 JPEG，**不做降采样**。
    ///
    /// 与 `jpegData(from:quality:)` 的区别是本方法的唯一职责边界：
    /// 那个方法会先降采样成缩略图，只能用于网格/相簿的预览文件；
    /// 水印成品必须是全分辨率——取证照片打印、放大看焊缝都得靠它。
    ///
    /// 这个区分是踩过坑才加上的：`CapturePipeline` 曾经直接调
    /// `jpegData(from:)` 编码水印图，结果每张「水印成品」只有 512px、
    /// 7–20 KB，详情页放大后糊成一片。存量的 54 条要靠批量重烧才能修复。
    public func fullSizeJPEGData(from image: CGImage, quality: CGFloat = 0.85) throws -> Data {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ThumbnailError.encodingFailed
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw ThumbnailError.encodingFailed
        }
        return buffer as Data
    }

    /// 降采样并编码为 JPEG 字节，供调用方落盘或加密后落盘。
    public func jpegData(from image: CGImage, quality: CGFloat = 0.82) throws -> Data {
        guard let thumbnail = makeThumbnail(from: image) else {
            throw ThumbnailError.renderFailed(width: image.width, height: image.height)
        }

        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ThumbnailError.encodingFailed
        }
        CGImageDestinationAddImage(
            destination,
            thumbnail,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw ThumbnailError.encodingFailed
        }
        return buffer as Data
    }

    // MARK: - 路径语义

    /// 缓存内相对路径：`thumbs/<photoId>@<maxEdge>.jpg`。
    ///
    /// 带上边长上限是刻意的：调大上限后新旧缓存并存，不会让列表继续吃旧的小图，
    /// 也不会在调回原值后命中一批过期文件。
    public static func relativePath(forPhotoId photoId: String, maxEdge: Int) throws -> String {
        let name = try fileNameComponent(for: photoId)
        return "\(directoryName)/\(name)@\(max(1, maxEdge)).jpg"
    }

    /// 本实例的缓存内相对路径。
    public func relativePath(forPhotoId photoId: String) throws -> String {
        try Self.relativePath(forPhotoId: photoId, maxEdge: maxEdge)
    }

    /// 落库用的相对路径（相对沙盒根）：`Caches/thumbs/<photoId>@<maxEdge>.jpg`，
    /// 与 `Photo.thumbPath` / `FileAsset(kind: .thumb).relPath` 的既有形态一致。
    public static func assetRelPath(forPhotoId photoId: String, maxEdge: Int) throws -> String {
        "\(assetRoot)/" + (try relativePath(forPhotoId: photoId, maxEdge: maxEdge))
    }

    /// 本实例的落库相对路径。
    public func assetRelPath(forPhotoId photoId: String) throws -> String {
        try Self.assetRelPath(forPhotoId: photoId, maxEdge: maxEdge)
    }

    /// 把 `assetRelPath` 的落库形态还原成**相对缓存根目录**的路径。
    ///
    /// 存在的理由：落库路径带 `Caches/` 前缀（为了让 `FileAsset.relPath` 形态统一），
    /// 而文件实际写在 `Caches/` 之下。调用方若自己 `dropFirst("Caches/")`，
    /// 就把前缀知识泄漏到了界面层——前缀一旦改动，UI 会静默读不到图。
    /// 由本类型提供正反两个方向，才是这条约定的正确归属。
    public static func storagePath(fromAssetRelPath relPath: String) -> String {
        let prefix = assetRoot + "/"
        return relPath.hasPrefix(prefix) ? String(relPath.dropFirst(prefix.count)) : relPath
    }

    /// 挡住能拼出越界路径的标识：`/`、`\`、`..`、NUL 一出现就当错误，不做静默改写——
    /// 静默改写会让「写进去的文件」与「写进数据库的路径」对不上，比直接报错难查得多。
    private static func fileNameComponent(for photoId: String) throws -> String {
        guard !photoId.isEmpty,
              !photoId.contains("/"),
              !photoId.contains("\\"),
              !photoId.contains(".."),
              !photoId.contains("\0")
        else {
            throw ThumbnailError.invalidPhotoId(photoId)
        }
        return photoId
    }

    // MARK: - 缓存落盘 / 命中

    /// 降采样编码后写入 `<rootURL>/thumbs/`，返回写入的相对路径（相对 `rootURL`）。
    @discardableResult
    public func writeJPEG(
        _ image: CGImage,
        forPhotoId photoId: String,
        rootURL: URL
    ) throws -> String {
        try write(jpegData(from: image), forPhotoId: photoId, rootURL: rootURL)
    }

    /// 写入已编码的缩略图字节，返回相对路径。
    @discardableResult
    public func write(
        _ jpegData: Data,
        forPhotoId photoId: String,
        rootURL: URL
    ) throws -> String {
        let relPath = try relativePath(forPhotoId: photoId)
        let target = rootURL.appendingPathComponent(relPath)
        do {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jpegData.write(to: target, options: .atomic)
        } catch {
            throw ThumbnailError.writeFailed("\(relPath): \(error)")
        }
        return relPath
    }

    /// 读缓存。未命中返回 nil——缩略图可被系统随时回收，缺图是正常状态，
    /// 调用方此时回落到「重新渲染」或「占位图」，不该当异常处理。
    public func cachedThumbnail(forPhotoId photoId: String, rootURL: URL) -> CGImage? {
        guard let relPath = try? relativePath(forPhotoId: photoId) else { return nil }
        let target = rootURL.appendingPathComponent(relPath)
        // 缩略图落盘时是正向位图，仍走一次 ImageDecoder：缓存可能来自旧版本
        // （那时没做方向归一化），读的时候再归一化能把存量缓存一起救回来。
        return ImageDecoder.decode(contentsOf: target)
    }
}
