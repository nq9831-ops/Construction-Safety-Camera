import CoreGraphics
import CoreImage
import Foundation

/// 把防伪载荷编码成二维码位图。
///
/// 为什么放在 `CSCore` 而不是 App 层：二维码是「取证可信度」的一部分，
/// 与哈希同层；而且 `WatermarkRenderer` 要在 macOS 测试目标里直接跑，
/// 不能依赖 UIKit。
///
/// 只依赖 CoreImage 的 `CIFilter.qrCodeGenerator()`——系统自带、无需联网、
/// 没有第三方依赖。生成的图是单通道位图，由调用方决定怎么合成。
public enum QRCodeRenderer {

    /// 二维码边长相对画幅短边的比例。
    ///
    /// 太小扫不出来（打印出来尤其），太大就把画面占了。12% 是按 A4 打印后
    /// 约 2cm 见的方，手机与常见扫码器都能读。
    public static let sizeRatio: CGFloat = 0.12

    /// 二维码四周留白相对二维码边长的比例。扫码器需要一圈静默区。
    public static let quietZoneRatio: CGFloat = 0.08

    /// 编码 `payload` 为二维码位图。失败返回 `nil`——调用方据此跳过绘制，
    /// 绝不能因为二维码失败而让整张水印图渲染不出来。
    public static func makeImage(payload: String, scale: CGFloat = 10) -> CGImage? {
        guard !payload.isEmpty else { return nil }

        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(payload.utf8), forKey: "inputMessage")
        // M 级纠错：约 15% 冗余，能在打印/反光条件下仍扫得出，
        // 又不会把码点撑得太大（H 级会让同样内容多出近一倍模块）。
        filter?.setValue("M", forKey: "inputCorrectionLevel")

        guard let output = filter?.outputImage else { return nil }

        // 生成图只有几十像素，必须放大才能打印。用最近邻插值，
        // 双线性会把模块边缘糊成灰色，扫码器反而更难判。
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(scaled, from: scaled.extent)
    }

    /// 计算二维码在给定画幅里的落点（画幅坐标系，原点左下）。
    ///
    /// 贴在**水印块的另一侧**：水印在底部时二维码在右上，反之亦然。
    /// 同侧会与底衬重叠——底衬是半透明黑，码点压上去扫不出来。
    public static func frame(
        inCanvasOf size: CGSize,
        watermarkPosition: WatermarkLayout.Position,
        inset: CGFloat
    ) -> CGRect {
        let shortEdge = min(size.width, size.height)
        let side = max(1, shortEdge * sizeRatio)
        // 与水印反侧：水印在底 → 码在顶。
        let isTop = watermarkPosition == .bottom
        let y = isTop ? (size.height - inset - side) : inset
        let x = size.width - inset - side
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// 定位小地图的落点：与二维码同高、左侧相邻——两者都是「位置」证据，视觉成组。
    /// 剩余宽度放不下（小画幅）时返回 `nil`，调用方跳过绘制。
    public static func miniMapFrame(
        inCanvasOf size: CGSize,
        watermarkPosition: WatermarkLayout.Position,
        inset: CGFloat
    ) -> CGRect? {
        let qr = frame(inCanvasOf: size, watermarkPosition: watermarkPosition, inset: inset)
        let gap = max(8, qr.width * 0.06)
        let x = qr.minX - gap - qr.width
        guard x >= inset else { return nil }
        return CGRect(x: x, y: qr.minY, width: qr.width, height: qr.height)
    }
}
