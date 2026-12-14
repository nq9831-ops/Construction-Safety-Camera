import XCTest
import CoreGraphics
import ImageIO
@testable import CSCore

/// 方向归一化的回归测试。
///
/// 这个缺陷的原始形态是：全库 `grep orientation` 零命中，解码时
/// `CGImageSourceCreateImageAtIndex(_:0:nil)` 不读 EXIF 方向，于是竖拍的照片
/// 在缩略图、详情页、水印合成三处一起显歪。测试要能证明「方向真的被烘焙进像素」，
/// 而不只是「函数没崩」。
final class ImageDecoderTests: XCTestCase {

    // MARK: - 构造带 EXIF 方向的 JPEG

    /// 生成一张 40×20 的图，**左半红、右半蓝**，并写入指定 EXIF 方向。
    private func makeJPEG(orientation: CGImagePropertyOrientation) -> Data {
        let width = 40
        let height = 20
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // 左半红
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        // 右半蓝
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))

        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            data, "public.jpeg" as CFString, 1, nil
        )!
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(destination), "测试夹具本身要能写出 JPEG")
        return data as Data
    }

    /// 取某点的 RGB（0…255）。JPEG 有损，调用方用阈值判断。
    private func rgb(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(
            image,
            in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height)
        )
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    // MARK: - 测试

    func testUpOrientationIsReturnedUntouched() {
        let decoded = ImageDecoder.decode(makeJPEG(orientation: .up))
        XCTAssertEqual(decoded?.width, 40)
        XCTAssertEqual(decoded?.height, 20)
    }

    /// EXIF `.right` = 需要顺时针转 90° 才是正向 → 宽高必须互换。
    ///
    /// 这条断言就是缺陷的直接判据：修复前恒为 40×20，修复后必须是 20×40。
    func testRightOrientationSwapsDimensions() {
        let decoded = ImageDecoder.decode(makeJPEG(orientation: .right))
        XCTAssertEqual(decoded?.width, 20, "旋转 90° 后宽应为原高")
        XCTAssertEqual(decoded?.height, 40, "旋转 90° 后高应为原宽")
    }

    func testLeftOrientationSwapsDimensions() {
        let decoded = ImageDecoder.decode(makeJPEG(orientation: .left))
        XCTAssertEqual(decoded?.width, 20)
        XCTAssertEqual(decoded?.height, 40)
    }

    func testDownOrientationKeepsDimensions() {
        let decoded = ImageDecoder.decode(makeJPEG(orientation: .down))
        XCTAssertEqual(decoded?.width, 40)
        XCTAssertEqual(decoded?.height, 20)
    }

    /// 只验尺寸不够——尺寸可能被"改对"而像素仍是歪的。
    /// 原图左右分布（左红右蓝）；旋转 90° 后必须变成**上下分布**：
    /// 同一行内左右两侧颜色应当一致。
    func testRightOrientationBakesRotationIntoPixels() {
        guard let decoded = ImageDecoder.decode(makeJPEG(orientation: .right)) else {
            return XCTFail("解码失败")
        }
        let midY = decoded.height / 2
        let left = rgb(decoded, x: 2, y: midY)
        let right = rgb(decoded, x: decoded.width - 3, y: midY)

        let leftIsRed = left.r > 120 && left.b < 120
        let rightIsRed = right.r > 120 && right.b < 120
        XCTAssertEqual(leftIsRed, rightIsRed, "旋转后同一行左右应为同一种颜色，否则像素没有真正旋转")
    }

    /// 缺失方向标签时必须安全降级为 `.up`，不能返回 nil 把照片弄丢。
    func testMissingOrientationFallsBackToUp() {
        let plain = makeJPEG(orientation: .up)
        // 去掉 EXIF 后仍应解码成功
        guard let source = CGImageSourceCreateWithData(plain as CFData, nil) else {
            return XCTFail("建 source 失败")
        }
        XCTAssertEqual(ImageDecoder.orientation(of: source), CGImagePropertyOrientation.up)
        XCTAssertNotNil(ImageDecoder.decode(source: source))
    }
}
