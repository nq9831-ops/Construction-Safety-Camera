import Foundation

/// 闪光灯档位。
///
/// 三档而不是两档：「自动」是工地白天/室内切换时最常用的那档，
/// 只给开/关会让用户每次进室内都要手动点一次。
public enum CameraFlashMode: String, CaseIterable, Sendable, Equatable {
    case off
    case auto
    case on

    /// 点按后的下一档：关 → 自动 → 开 → 关。
    ///
    /// 循环必须闭合——最后回到 `off`，否则闪光灯一旦打开就再也关不掉。
    public var next: CameraFlashMode {
        switch self {
        case .off: .auto
        case .auto: .on
        case .on: .off
        }
    }
}

/// 镜头位置。
public enum CameraLens: String, CaseIterable, Sendable, Equatable {
    case back
    case front

    public var toggled: CameraLens {
        self == .back ? .front : .back
    }

    /// 前置镜头没有闪光灯。UI 与执行层都据此禁用相关控件，
    /// 而不是让用户点一个永远不生效的按钮。
    public var supportsFlash: Bool {
        self == .back
    }
}

/// 变焦范围与夹取。
///
/// 下限 1×：低于 1× 会把镜头边缘之外的画面拉进取景器。
/// 上限 8×：再往上只是数字裁切，取证照片会糊到看不清隐患细节。
public enum CameraZoom {
    public static let minimum: CGFloat = 1.0
    public static let maximum: CGFloat = 8.0

    public static func clamp(_ factor: CGFloat) -> CGFloat {
        min(max(factor, minimum), maximum)
    }
}
