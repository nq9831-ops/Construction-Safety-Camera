import CoreGraphics

/// ui-design §2 的视觉 token —— 颜色 / 字号 / 间距 / 圆角 / 触控目标的单一真相源。
///
/// 文档要求（§2 开头）：所有数值集中在此，界面层禁止散写。本文件只依赖 CoreGraphics，
/// 不导入 UIKit / AppKit / SwiftUI —— 水印渲染、PDF 导出等非界面层同样要读这些值，
/// 且 token 要能在 macOS 命令行下跑测试。
///
/// 外部标准与项目自定值的区分见文档 §2 表头：本文件只承载数值，不对来源做判断。

// MARK: - 颜色

/// 一个与色彩空间无关的 sRGB 颜色值，分量范围 0…1。
///
/// 不绑定 UIKit / SwiftUI 的类型，需要平台颜色时用 `cgColor` 转换。
public struct RGBAColor: Sendable, Equatable, Hashable {

    /// 红分量，0…1。
    public let red: Double

    /// 绿分量，0…1。
    public let green: Double

    /// 蓝分量，0…1。
    public let blue: Double

    /// 不透明度，0…1。
    public let alpha: Double

    /// 用 sRGB 分量构造。分量不在 0…1 内属于调用方错误，此处不夹取，
    /// 以免掩盖 token 定义本身写错（判据见 §6 对比度检查）。
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// sRGB 色彩空间的 `CGColor`，用于 CoreGraphics 渲染（水印合成、PDF 绘制）。
    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// 浅色 / 深色两套取值。文档 §1：默认浅色，深色作为可选主题。
public enum Appearance: String, Sendable, CaseIterable {
    case light
    case dark
}

/// 语义色（§2.1）。界面只引用语义名，不写十六进制。
public enum SemanticColor: String, Sendable, CaseIterable {

    /// 页面底色
    case bgBase

    /// 卡片 / 浮层
    case bgSurface

    /// 主文本
    case textPrimary

    /// 次要文本（60% 不透明）
    case textSecondary

    /// 主操作
    case accent

    /// 删除 / 告警
    case danger

    /// 已保存 / 已加密
    case success

    /// 水印底衬（纯黑 60%）
    case watermarkBG

    /// 该语义色在指定主题下的取值。数值严格取自 §2.1 表格。
    public func color(in appearance: Appearance) -> RGBAColor {
        switch self {
        case .bgBase:
            switch appearance {
            case .light: RGBAColor(red: 1, green: 1, blue: 1)              // #FFFFFF
            case .dark: RGBAColor(red: 0, green: 0, blue: 0)               // #000000
            }
        case .bgSurface:
            switch appearance {
            case .light: RGBAColor(red: 242 / 255, green: 242 / 255, blue: 247 / 255)  // #F2F2F7
            case .dark: RGBAColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255)      // #1C1C1E
            }
        case .textPrimary:
            switch appearance {
            case .light: RGBAColor(red: 0, green: 0, blue: 0)               // #000000
            case .dark: RGBAColor(red: 1, green: 1, blue: 1)                // #FFFFFF
            }
        case .textSecondary:
            switch appearance {
            case .light: RGBAColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.6)     // #3C3C43 @60%
            case .dark: RGBAColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.6)   // #EBEBF5 @60%
            }
        case .accent:
            switch appearance {
            case .light: RGBAColor(red: 0, green: 102 / 255, blue: 204 / 255)     // #0066CC
            case .dark: RGBAColor(red: 10 / 255, green: 132 / 255, blue: 1)        // #0A84FF
            }
        case .danger:
            switch appearance {
            case .light: RGBAColor(red: 215 / 255, green: 0, blue: 21 / 255)       // #D70015
            case .dark: RGBAColor(red: 1, green: 69 / 255, blue: 58 / 255)         // #FF453A
            }
        case .success:
            switch appearance {
            case .light: RGBAColor(red: 36 / 255, green: 138 / 255, blue: 61 / 255)   // #248A3D
            case .dark: RGBAColor(red: 48 / 255, green: 209 / 255, blue: 88 / 255)    // #30D158
            }
        case .watermarkBG:
            switch appearance {
            case .light: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.6)   // #000000 @60%
            case .dark: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.6)    // #000000 @60%
            }
        }
    }
}

// MARK: - 字号

/// 字重档位。rawValue 取系统字重的数值表示（400/600/700），便于比较与映射。
public enum FontWeight: Int, Sendable, Comparable, CaseIterable {
    case regular = 400
    case semibold = 600
    case bold = 700

    public static func < (lhs: FontWeight, rhs: FontWeight) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 字号阶梯（§2.2）。文档禁止阶梯外的字号，因此这里是封闭枚举。
///
/// `body` 与 `bodyStrong` 同为 15pt —— 层级靠字重区分，不是靠字号。
/// 这不是笔误：为了「严格递增」把其中一档改成 14 或 16 会直接违反 §2.2。
public enum Typography: String, Sendable, CaseIterable, Equatable {
    case caption
    case footnote
    case body
    case bodyStrong
    case title3
    case title2
    case largeTitle

    /// 字号，点。
    public var size: CGFloat {
        switch self {
        case .caption: 11
        case .footnote: 13
        case .body: 15
        case .bodyStrong: 15
        case .title3: 20
        case .title2: 22
        case .largeTitle: 34
        }
    }

    /// 字重。
    public var weight: FontWeight {
        switch self {
        case .caption, .footnote, .body: .regular
        case .bodyStrong, .title3: .semibold
        case .title2, .largeTitle: .bold
        }
    }
}

// MARK: - 间距与圆角

/// 间距档位（§2.3，4pt 栅格）。
public enum Spacing: Int, Sendable, CaseIterable, Comparable {
    case xxs = 4
    case xs = 8
    case sm = 12
    case md = 16
    case lg = 24
    case xl = 32

    /// 页面左右边距固定 16（§2.3）。与 `md` 同值，但语义独立——改栅格不应牵动页面边距。
    public static let pageInset: CGFloat = 16

    /// 点值。
    public var points: CGFloat { CGFloat(rawValue) }

    public static func < (lhs: Spacing, rhs: Spacing) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// 圆角档位（§2.3）。
public enum CornerRadius: Int, Sendable, CaseIterable {
    /// 小控件
    case small = 6
    /// 卡片
    case card = 10
    /// 浮层与大图
    case sheet = 16

    /// 点值。
    public var points: CGFloat { CGFloat(rawValue) }
}

// MARK: - 触控目标

/// 触控尺寸下限（§2.4）。
public enum Metrics {
    /// 任何可点元素的最小边长，44 × 44 pt。
    public static let minimumTouchTarget: CGFloat = 44

    /// 主操作按钮的实际点击区高度下限。
    public static let primaryButtonMinHeight: CGFloat = 56
}
