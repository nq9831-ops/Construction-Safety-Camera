import Foundation
import CoreGraphics
import ImageIO

/// 解码带 EXIF 方向的图片，并把它「烘焙」成正向位图。
///
/// 为什么需要这一层：AVFoundation 拍出的 JPEG 通常以传感器原始朝向存储，
/// 正向信息写在 EXIF 的 `kCGImagePropertyOrientation` 里，像素本身是歪的。
/// `CGImageSourceCreateImageAtIndex(_:0:nil)` 只解像素、**不读该标签**，
/// 于是解码出来的位图就是歪的——缩略图歪、详情页歪、更糟的是水印会被
/// 按歪的方向烧进像素（那一步不可逆）。全库此前 `grep orientation` 零命中，
/// 就是这个缺陷的完整形状。
///
/// 归一化必须发生在**解码这一处**，而不是每个显示点各自旋转：
/// 消费方有缩略图、水印合成、PDF 报告、详情页四条，漏掉任何一条都会出现
/// 「有的地方正、有的地方歪」。
public enum ImageDecoder {

    /// 解码字节并按 EXIF 方向烘焙正向。
    public static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(source: source)
    }

    /// 解码文件并按 EXIF 方向烘焙正向。
    public static func decode(contentsOf url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decode(source: source)
    }

    /// 解码首个图像并按 EXIF 方向烘焙正向。
    ///
    /// **方向交给系统**：`kCGImageSourceCreateThumbnailWithTransform` 会让 ImageIO
    /// 自己把 EXIF 方向烘焙进像素。自己写变换矩阵那条路（`normalized`）在真机上暴露过
    /// 缺陷——矩阵按 UIKit 坐标（y 向下）写，却用 `CGContext.concatenate` 应用在
    /// CoreGraphics 坐标（y 向上），宽高比非 1 的图上内容整体偏移，照片上半截变纯白。
    /// 系统的实现没有这个坐标系陷阱。
    public static func decode(source: CGImageSource) -> CGImage? {
        // 8192 而不是 4096：`.photo` 预设出 4032×3024，阈值必须高于它，
        // 否则原图会被缩一次——取证照片要的是全分辨率。
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 8192,
        ]
        if let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return oriented
        }
        // 退回自己烘焙：系统路径失败时宁可要一张可能歪的图，也不要 nil。
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return normalized(image, orientation: orientation(of: source))
    }

    /// 读 EXIF 方向。缺失或无法解析时按 `.up` 处理——宁可当作正图，
    /// 也不要因为一个坏标签让整张照片解不出来。
    public static func orientation(of source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = properties[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: raw)
        else { return .up }
        return orientation
    }

    /// 把方向烘焙进像素，返回正向位图。
    ///
    /// 用 `CGContext` 重绘而不是 `CIImage.oriented(forExifOrientation:)`：
    /// 后者要多引一个框架、多建一个上下文，而这里只是个 8 分支的仿射变换。
    /// 变换矩阵取自 Apple 的经典解法：先旋转、再翻转，两步都在**原图坐标系**里
    /// 表达，最后把原图绘制到 `0,0,width,height`。
    public static func normalized(_ image: CGImage, orientation: CGImagePropertyOrientation) -> CGImage {
        guard orientation != .up else { return image }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)

        let swapsAxes = orientation == .left || orientation == .right
            || orientation == .leftMirrored || orientation == .rightMirrored
        let targetWidth = swapsAxes ? image.height : image.width
        let targetHeight = swapsAxes ? image.width : image.height

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            // 建不出上下文时返回原图：歪的照片也胜过打不开。
            return image
        }

        var transform = CGAffineTransform.identity
        switch orientation {
        case .down, .downMirrored:
            transform = transform.translatedBy(x: width, y: height).rotated(by: .pi)
        case .left, .leftMirrored:
            transform = transform.translatedBy(x: width, y: 0).rotated(by: .pi / 2)
        case .right, .rightMirrored:
            transform = transform.translatedBy(x: 0, y: height).rotated(by: -.pi / 2)
        case .up, .upMirrored:
            break
        @unknown default:
            return image
        }

        switch orientation {
        case .upMirrored, .downMirrored:
            transform = transform.translatedBy(x: width, y: 0).scaledBy(x: -1, y: 1)
        case .leftMirrored, .rightMirrored:
            transform = transform.translatedBy(x: height, y: 0).scaledBy(x: -1, y: 1)
        case .up, .down, .left, .right:
            break
        @unknown default:
            return image
        }

        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
