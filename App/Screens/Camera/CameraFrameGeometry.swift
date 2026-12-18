import AVFoundation
import CoreGraphics
import CSCore
import SwiftUI

// MARK: - 成片尺寸

extension CameraSession {
    /// 成片的像素尺寸，已按界面朝向换向（横屏时宽 > 高）。
    ///
    /// 取景器按这个比例完整显示成片，水印预览才能与成片逐项同比例。
    /// 相机不可用（模拟器）时按当前画幅的典型输出尺寸估算，布局照常可验证。
    var photoPixelSize: CGSize {
        let dimensions: CGSize
        if let device = currentDevice {
            let format = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            dimensions = CGSize(width: CGFloat(format.width), height: CGFloat(format.height))
        } else {
            dimensions = aspect == .ratio4_3
                ? CGSize(width: 4032, height: 3024)
                : CGSize(width: 3840, height: 2160)
        }
        let nativeLandscape = dimensions.width >= dimensions.height
        if nativeLandscape == OrientationController.shared.isLandscape {
            return dimensions
        }
        return CGSize(width: dimensions.height, height: dimensions.width)
    }
}

// MARK: - 取景框几何

/// 取景框的几何：取景器按成片比例**完整**显示（不足处留黑边），控件全部放在画面之外。
///
/// 为什么必须完整显示：以前取景器铺满屏幕、裁掉成片多出来的部分——横屏时成片比屏幕
/// 「高」，下缘在屏幕之外；竖屏时成片比屏幕「宽」，左缘在屏幕之外。贴着成片边缘的
/// 水印，真实位置根本不在屏幕上，预览摆在哪里都对不上（真机复现）。
/// 系统相机同样是按成片比例留黑边显示的，这也是「所见即所得」唯一成立的前提。
struct CameraFrameLayout {
    /// 横屏：画面上方留给「最近一张 · 拍摄信息 · 录像计时」这一条。
    static let landscapeTopStrip: CGFloat = 54
    /// 横屏：画面下方留给九栏目条。
    static let landscapeBottomStrip: CGFloat = 46
    /// 竖屏：安全区之上留给顶栏（52pt）与拍摄信息胶囊（44pt）。
    static let portraitTopOffset: CGFloat = 104
    /// 竖屏：安全区之下留给快门行（94pt）与九栏目条（44pt）。
    static let portraitBottomOffset: CGFloat = 152

    /// 全屏尺寸。
    let size: CGSize
    let insets: EdgeInsets
    let isLandscape: Bool
    /// 成片宽高比（宽 ÷ 高）。
    let photoAspect: CGFloat

    init(size: CGSize, insets: EdgeInsets, isLandscape: Bool, photoAspect: CGFloat) {
        self.size = size
        self.insets = insets
        self.isLandscape = isLandscape
        self.photoAspect = photoAspect
    }

    /// 取景视图的 frame（全屏坐标）。控件都落在它之外。
    var frameRect: CGRect {
        if isLandscape {
            let top = insets.top + Self.landscapeTopStrip
            return CGRect(
                x: insets.leading,
                y: top,
                width: max(0, size.width - insets.leading - insets.trailing),
                height: max(0, size.height - top - insets.bottom - Self.landscapeBottomStrip)
            )
        }
        let top = insets.top + Self.portraitTopOffset
        let bottom = insets.bottom + Self.portraitBottomOffset
        return CGRect(
            x: 0,
            y: top,
            width: size.width,
            height: max(0, size.height - top - bottom)
        )
    }

    /// 成片画面本身：在取景视图内按比例居中。
    var photoRect: CGRect {
        Self.aspectFit(aspect: photoAspect, in: frameRect)
    }

    /// 横屏画面左侧黑边的宽度（工具与变焦放在这里）。
    var landscapeLeadingBand: CGFloat { max(0, photoRect.minX - insets.leading) }

    /// 横屏画面右侧黑边的宽度（快拍 / 快门 / 录像放在这里）。
    var landscapeTrailingBand: CGFloat {
        max(0, size.width - insets.trailing - photoRect.maxX)
    }

    /// 在矩形内按宽高比等比居中。
    static func aspectFit(aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard aspect > 0, aspect.isFinite, rect.width > 0, rect.height > 0 else { return rect }
        var width = rect.width
        var height = width / aspect
        if height > rect.height {
            height = rect.height
            width = height * aspect
        }
        return CGRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        )
    }
}
