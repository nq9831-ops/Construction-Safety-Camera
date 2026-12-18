// 生成 App 图标（1024×1024，无透明通道）。
//
//   swift Scripts/render-app-icon.swift <输出目录>
//
// 输出两张：浅色外观与深色外观（背景深浅不同，图形一致）。
// 构图 = 安全员的两件核心装备：头顶**安全帽**（中脊线 + 帽檐）与
// 胸口**挂装式取证相机**（执法记录仪样式：深色机身、品牌橙镜头环、录制指示灯）。
// 全部矢量直接栅格化，任何尺寸下边缘干净；点缀色与 App 内品牌橙 (#FF6B00) 同源。
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let side = 1024

private func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// 把「顶点在上的坐标」（y 向下）换成 CoreGraphics 坐标（y 向上）。
private func flipY(_ y: CGFloat) -> CGFloat { CGFloat(side) - y }

private func roundedRect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, r: CGFloat) -> CGPath {
    CGPath(
        roundedRect: CGRect(x: x, y: flipY(y + h), width: w, height: h),
        cornerWidth: r,
        cornerHeight: r,
        transform: nil
    )
}

/// CoreGraphics 没有 `fill(CGPath)` 便捷方法：统一走 addPath + fillPath。
private func fill(_ ctx: CGContext, _ path: CGPath) {
    ctx.addPath(path)
    ctx.fillPath()
}

private func render(bgTop: UInt32, bgBottom: UInt32, helmetTop: UInt32, helmetBottom: UInt32, bodyTop: UInt32, bodyBottom: UInt32) -> CGImage? {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // noneSkipLast：图标不能带透明通道，否则上传/安装会被拒。
    guard let ctx = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }

    // 1) 背景：深石墨纵向渐变 + 安全帽后方一圈很轻的提亮（给构图一个深度中心）。
    let bg = CGGradient(
        colorsSpace: space,
        colors: [color(bgTop), color(bgBottom)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        bg,
        start: CGPoint(x: CGFloat(side) / 2, y: CGFloat(side)),
        end: CGPoint(x: CGFloat(side) / 2, y: 0),
        options: []
    )
    let lift = CGGradient(
        colorsSpace: space,
        colors: [color(0xFFFFFF, alpha: 0.05), color(0xFFFFFF, alpha: 0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawRadialGradient(
        lift,
        startCenter: CGPoint(x: 512, y: flipY(330)),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: flipY(330)),
        endRadius: 430,
        options: []
    )

    // 2) 安全帽投影：帽檐下方的软接触阴影（径向渐变淡出，不用生硬的实心椭圆）。
    let shadow = CGGradient(
        colorsSpace: space,
        colors: [color(0x000000, alpha: 0.32), color(0x000000, alpha: 0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.saveGState()
    ctx.translateBy(x: 512, y: flipY(508))
    ctx.scaleBy(x: 1, y: 0.15)
    ctx.drawRadialGradient(
        shadow,
        startCenter: .zero,
        startRadius: 0,
        endCenter: .zero,
        endRadius: 260,
        options: []
    )
    ctx.restoreGState()

    // 3) 安全帽：帽冠（带纵向渐变的白色弧顶）→ 中脊线（真实施工安全帽的识别特征）→ 帽檐。
    let dome = CGMutablePath()
    dome.move(to: CGPoint(x: 272, y: flipY(420)))
    dome.addCurve(
        to: CGPoint(x: 512, y: flipY(176)),
        control1: CGPoint(x: 278, y: flipY(296)),
        control2: CGPoint(x: 382, y: flipY(176))
    )
    dome.addCurve(
        to: CGPoint(x: 752, y: flipY(420)),
        control1: CGPoint(x: 642, y: flipY(176)),
        control2: CGPoint(x: 746, y: flipY(296))
    )
    dome.closeSubpath()
    ctx.saveGState()
    ctx.addPath(dome)
    ctx.clip()
    let domeFill = CGGradient(
        colorsSpace: space,
        colors: [color(helmetTop), color(helmetBottom)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        domeFill,
        start: CGPoint(x: 512, y: flipY(176)),
        end: CGPoint(x: 512, y: flipY(420)),
        options: []
    )
    // 中脊线：帽冠正中的一条圆角凸条，让剪影读作「安全帽」而不是「圆顶」。
    ctx.setFillColor(color(0xD6D9E0))
    fill(ctx, roundedRect(x: 494, y: 188, w: 36, h: 222, r: 18))
    ctx.restoreGState()

    // 帽檐（与帽冠底部重叠融合）。
    ctx.setFillColor(color(helmetTop))
    fill(ctx, roundedRect(x: 224, y: 408, w: 576, h: 66, r: 33))

    // 4) 胸挂取证相机：深色机身 + 品牌橙镜头环 + 录制指示灯 + 底部背夹。
    ctx.setFillColor(color(0x000000, alpha: 0.28))
    fill(ctx, roundedRect(x: 306, y: 568, w: 412, h: 258, r: 58))
    let bodyFill = CGGradient(
        colorsSpace: space,
        colors: [color(bodyTop), color(bodyBottom)] as CFArray,
        locations: [0, 1]
    )!
    ctx.saveGState()
    ctx.addPath(roundedRect(x: 300, y: 556, w: 424, h: 258, r: 58))
    ctx.clip()
    ctx.drawLinearGradient(
        bodyFill,
        start: CGPoint(x: 512, y: flipY(556)),
        end: CGPoint(x: 512, y: flipY(814)),
        options: []
    )
    ctx.restoreGState()
    // 机身顶面一条很轻的高光，给出「金属倒角」的材质感。
    ctx.setFillColor(color(0xFFFFFF, alpha: 0.07))
    fill(ctx, roundedRect(x: 306, y: 562, w: 412, h: 60, r: 52))
    // 背夹：底部居中的小块，说明是「挂装」而非悬浮的方块。
    ctx.setFillColor(color(0x101216))
    fill(ctx, roundedRect(x: 452, y: 814, w: 120, h: 26, r: 13))

    // 镜头：品牌橙精密环 + 深色镜筒 + 镜片 + 高光（位于机身左侧，执法记录仪的布局）。
    let lensCenter = CGPoint(x: 392, y: flipY(686))
    ctx.setFillColor(color(0xFF6B00))
    ctx.addArc(center: lensCenter, radius: 84, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.setFillColor(color(0x23262E))
    ctx.addArc(center: lensCenter, radius: 66, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.setFillColor(color(0x0E1014))
    ctx.addArc(center: lensCenter, radius: 54, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.setStrokeColor(color(0x333943))
    ctx.setLineWidth(6)
    ctx.addArc(center: lensCenter, radius: 44, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.setFillColor(color(0xFFFFFF, alpha: 0.55))
    ctx.fillEllipse(in: CGRect(x: lensCenter.x - 26, y: lensCenter.y - 6, width: 30, height: 30))

    // 录制指示灯：右上角的品牌橙圆点（取证中）。
    ctx.setFillColor(color(0xFF6B00, alpha: 0.30))
    ctx.addArc(center: CGPoint(x: 664, y: flipY(604)), radius: 24, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.setFillColor(color(0xFF6B00))
    ctx.addArc(center: CGPoint(x: 664, y: flipY(604)), radius: 14, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()

    return ctx.makeImage()
}

private func write(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

// 浅色外观：石墨底稍浅；深色外观：更接近纯黑。图形两版一致。
guard let light = render(
    bgTop: 0x3F444F, bgBottom: 0x17191F,
    helmetTop: 0xFFFFFF, helmetBottom: 0xDDE0E7,
    bodyTop: 0x31353E, bodyBottom: 0x1B1E24
), let dark = render(
    bgTop: 0x272A31, bgBottom: 0x0A0B0E,
    helmetTop: 0xFBFCFE, helmetBottom: 0xD9DCE2,
    bodyTop: 0x2A2E36, bodyBottom: 0x15171C
) else {
    fatalError("无法创建位图上下文")
}
try write(light, to: outputDirectory.appendingPathComponent("AppIcon-1024.png"))
try write(dark, to: outputDirectory.appendingPathComponent("AppIcon-1024-dark.png"))
print("已生成 AppIcon-1024.png / AppIcon-1024-dark.png 到 \(outputDirectory.path)")
