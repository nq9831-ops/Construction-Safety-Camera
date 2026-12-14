import Foundation
import CoreGraphics

/// 录制画幅比例。
///
/// 决定的是**录出来的文件尺寸**，不只是取景器上那条参考线：
/// 现场取证时用户看到的构图必须是最后存下来的那一个，
/// 所以这里做的是真实裁切，而不是只在预览上画个框。
///
/// 裁切规则：以源尺寸能完整容纳目标比例的方式居中裁，绝不放大。
public enum VideoAspect: String, CaseIterable, Sendable {
    /// 1:1，适合直接贴到检查表里。
    case square
    /// 4:3，与照片比例一致。
    case standard
    /// 16:9，最常见的视频比例。
    case wide

    public var title: String {
        switch self {
        case .square: "1:1"
        case .standard: "4:3"
        case .wide: "16:9"
        }
    }

    public var ratio: CGFloat {
        switch self {
        case .square: 1
        case .standard: 4.0 / 3.0
        case .wide: 16.0 / 9.0
        }
    }

    /// 把源尺寸居中裁到本比例，返回**偶数**宽高。
    ///
    /// 偶数不是洁癖：`AVCaptureMovieFileOutput` 与多数编码器要求宽高为偶数，
    /// 奇数尺寸会直接失败或静默降级，而错误要到录制结束才出现。
    ///
    /// - Parameter source: 传感器/输出给出的原始尺寸。
    /// - Returns: 裁切后的尺寸；源尺寸非法时返回 `.zero`。
    public func croppedSize(from source: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }

        let sourceRatio = source.width / source.height
        let width: CGFloat
        let height: CGFloat

        if sourceRatio > ratio {
            // 源更宽：高度用满，裁两侧
            height = source.height
            width = height * ratio
        } else {
            // 源更窄或正好：宽度用满，裁上下
            width = source.width
            height = width / ratio
        }

        return CGSize(
            width: (min(width, source.width) / 2).rounded(.down) * 2,
            height: (min(height, source.height) / 2).rounded(.down) * 2
        )
    }
}
