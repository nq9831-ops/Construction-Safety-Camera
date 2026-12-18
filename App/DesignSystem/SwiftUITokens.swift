import SwiftUI
import UIKit

// MARK: - 颜色

extension Color {
    /// `0xRRGGBB` → `Color`。设计稿 `:root` 的值都写成字面量，这里只负责换算。
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// 深浅两版色值 → 动态颜色。
    ///
    /// 运行时按当前 `userInterfaceStyle` 解析：整个 App 跟随系统（或用户在设置里
    /// 强制浅 / 深），相机 / 详情等被 `.preferredColorScheme(.dark)` 钉住的界面
    /// 在浅色环境下也会解析到深色值。渐变里的动态颜色同样自适应。
    init(
        light: UInt32, lightAlpha: CGFloat = 1,
        dark: UInt32, darkAlpha: CGFloat = 1
    ) {
        self.init(uiColor: UIColor { trait in
            let isDark = trait.userInterfaceStyle == .dark
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

/// 设计语言在 SwiftUI 中的唯一映射（`docs/design-proposal-v2.html` 的 CSS `:root`）。
///
/// 界面只引用这里的名字，不散写数值——改设计只需要改这一处。
/// 表面色（底板 / 文字 / 分隔线）是动态颜色，深浅两版各一对齐系统语义色；
/// 内容色（品牌橙、accent 蓝、状态色）与外观无关，两版共用。
enum CSToken {
    // MARK: 色板（表面色，深浅自适应）

    /// 页面底色：深 #000000 / 浅 #F2F2F7（systemGroupedBackground）。
    static let bg = Color(light: 0xF2F2F7, dark: 0x000000)
    /// 卡片底：深 #1C1C1E / 浅 #FFFFFF。
    static let panel = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    /// 次级底（嵌在 panel 上）：深 #2C2C2E / 浅 #E5E5EA。
    static let panel2 = Color(light: 0xE5E5EA, dark: 0x2C2C2E)
    /// 分隔线：深 rgba(84,84,88,.6) / 浅 rgba(60,60,67,.29)。
    static let separator = Color(
        light: 0x3C3C43, lightAlpha: 0.29,
        dark: 0x545456, darkAlpha: 0.6
    )
    /// 主文字：深 #FFFFFF / 浅 #000000。
    static let text = Color(light: 0x000000, dark: 0xFFFFFF)
    /// 次级文字：深 rgba(235,235,245,.6) / 浅 rgba(60,60,67,.6)。
    static let text2 = Color(
        light: 0x3C3C43, lightAlpha: 0.6,
        dark: 0xEBEBF5, darkAlpha: 0.6
    )
    /// 毛玻璃胶囊 chip / toast 的描边：深 白 12% / 浅 黑 9%。
    static let glassStroke = Color(
        light: 0x000000, lightAlpha: 0.09,
        dark: 0xFFFFFF, darkAlpha: 0.12
    )
    static let accent = Color(hex: 0x0A84FF)
    static let success = Color(hex: 0x30D158)
    static let danger = Color(hex: 0xFF453A)
    /// 品牌橙：栏目选中、快门环、主强调。
    static let orange = Color(hex: 0xFF6B00)
    /// 禁用态的快门（设计稿 `.shutterC.dis`：环 #8a5a30、芯 #b98a5a）。
    static let shutterDisabledRing = Color(hex: 0x8A5A30)
    static let shutterDisabledCore = Color(hex: 0xB98A5A)
    static let yellow = Color(hex: 0xFFD60A)
    static let amber = Color(hex: 0xFF9F0A)

    // 设置图标块的底色（取系统 dark 语义色）
    static let iconGray = Color(hex: 0x8E8E93)
    static let iconRed = Color(hex: 0xFF375F)
    static let iconIndigo = Color(hex: 0x5E5CE6)
    static let iconCyan = Color(hex: 0x64D2FF)
    static let iconPurple = Color(hex: 0xBF5AF2)
    static let iconDarkGray = Color(hex: 0x48484A)

    /// 统计卡底色（设计稿 `.stat .s`）：深 #15171B / 浅 #FFFFFF。
    static let statCard = Color(light: 0xFFFFFF, dark: 0x15171B)
    /// 待归档提示条：橙 12% 底 + 35% 描边。
    static let pendingBarFill = amber.opacity(0.12)
    static let pendingBarBorder = amber.opacity(0.35)
    /// 录制中快门的红环。
    static let recordingRed = Color(hex: 0xE0342B)

    // MARK: 渐变（科技风点缀，克制使用）

    /// 「施工中」状态大字：#FFD60A → #FF9F0A → #FF6B00。
    static let statusGradient = LinearGradient(
        colors: [yellow, amber, orange],
        startPoint: .leading,
        endPoint: .trailing
    )
    /// 栏目选中胶囊：#FF8A28 → #FF5A00。
    static let categorySelectedGradient = LinearGradient(
        colors: [Color(hex: 0xFF8A28), Color(hex: 0xFF5A00)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// 大标题：深 白 → #9FB0C4 / 浅 #1C1C1E → #6B7A8C。
    static let largeTitleGradient = LinearGradient(
        colors: [
            Color(light: 0x1C1C1E, dark: 0xFFFFFF),
            Color(light: 0x6B7A8C, dark: 0x9FB0C4),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    /// 统计卡渐变描边：深 白 22% → 4% / 浅 黑 10% → 2%。
    static let statCardStrokeGradient = LinearGradient(
        colors: [
            Color(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.22),
            Color(light: 0x000000, lightAlpha: 0.02, dark: 0xFFFFFF, darkAlpha: 0.04),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// 设置图标块的玻璃高光。
    static let iconGlassHighlight = LinearGradient(
        colors: [.white.opacity(0.28), .white.opacity(0), .black.opacity(0.18)],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: 尺寸

    static let cardRadius: CGFloat = 12
    static let capsuleRadius: CGFloat = 999
    static let iconBlockRadius: CGFloat = 7
    static let iconBlockSide: CGFloat = 29
    /// 相机页信息前置卡高度。
    static let infoCardHeight: CGFloat = 48
    static let shutterOuter: CGFloat = 80
    static let shutterRingWidth: CGFloat = 4
    static let shutterCore: CGFloat = 62
    /// 相机页两侧辅助键直径。
    static let modeButtonDiameter: CGFloat = 58
    /// 取景器四角 L 型角标边长。
    static let viewfinderCorner: CGFloat = 26
    /// 变焦徽章直径。
    static let zoomBadgeDiameter: CGFloat = 42

    // MARK: 字号

    static let largeTitleSize: CGFloat = 34
    static let bodySize: CGFloat = 17
    static let cardTitleSize: CGFloat = 10
    static let cardValueSize: CGFloat = 13.5
    static let countdownSize: CGFloat = 110
    /// 信息面板行字号。
    static let infoRowSize: CGFloat = 13
}

// MARK: - 按压反馈

/// 可点元素的按压反馈：弹簧缩放，≈ `cubic-bezier(.34,1.56,.64,1)` 的回弹手感。
struct PressScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleButtonStyle {
    static var pressScale: PressScaleButtonStyle { PressScaleButtonStyle() }

    static func pressScale(_ scale: CGFloat) -> PressScaleButtonStyle {
        PressScaleButtonStyle(scale: scale)
    }
}

// MARK: - 通用修饰与小组件

extension View {
    /// 渐变字：以前景样式实现，不裁剪布局，长标题不会被截。
    func gradientText(_ gradient: LinearGradient) -> some View {
        foregroundStyle(gradient)
    }

    /// 统计卡：深色底 + 渐变描边（设计稿 `.stat .s`）。
    func statCardStyle() -> some View {
        background(
            CSToken.statCard,
            in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                .strokeBorder(CSToken.statCardStrokeGradient, lineWidth: 1)
        )
    }

    /// 毛玻璃圆角卡：iOS material（blur + saturate 180%）。
    func materialCard(radius: CGFloat = CSToken.cardRadius) -> some View {
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// 把「按比例填满」的图片收进一个随父视图宽度的正方形（网格缩略图用）。
    ///
    /// 不能写 `Image.resizable().scaledToFill().aspectRatio(1, contentMode: .fit)`：
    /// 这种写法的最小宽度等于图片自身的像素宽度，LazyVGrid 的弹性列会被撑宽，
    /// 整页内容溢出屏幕（表现为网格整体左移、第一列被切）。这里用 Color.clear
    /// 定尺寸（最小尺寸恒为 0），图片放进 overlay，超出正方形的部分裁掉。
    func squareThumbnail() -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { self }
            .clipped()
    }

    /// 相机取景页的玻璃底：毛玻璃上再压一层暗色。
    ///
    /// 只用 system material 时，户外亮场景（白墙、天空、逆光）会把底衬冲成浅灰，
    /// 白色图标和文字就看不清了（iPhone 17 Pro 实拍复现）。压一层黑色半透明，
    /// 保证任何场景下都是暗底白字。
    func cameraGlass<S: Shape>(_ shape: S, tint: Double = 0.42) -> some View {
        background {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(tint)))
        }
    }
}

/// 设置页的 29pt 彩色圆角方块 + 白色 SF Symbol，叠一层玻璃高光。
struct SettingsIconBlock: View {
    let color: Color
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: CSToken.iconBlockSide, height: CSToken.iconBlockSide)
            .background(
                color,
                in: RoundedRectangle(cornerRadius: CSToken.iconBlockRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: CSToken.iconBlockRadius, style: .continuous)
                    .fill(CSToken.iconGlassHighlight)
                RoundedRectangle(cornerRadius: CSToken.iconBlockRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            }
    }
}

/// 胶囊 chip：栏目条与图库筛选共用同一外观。
/// 选中 = 橙色渐变底白字；未选中 = 毛玻璃底 + 主文字色（随外观解析）。
struct CSTagChip: View {
    let title: String
    let isSelected: Bool
    var count: Int? = nil
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold))
                        .opacity(0.85)
                }
            }
            .font(.system(size: 12, weight: isSelected ? .bold : .regular))
            .foregroundStyle(isSelected ? .white : CSToken.text)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background {
                if isSelected {
                    Capsule().fill(CSToken.categorySelectedGradient)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                        .overlay(Capsule().strokeBorder(CSToken.glassStroke, lineWidth: 1))
                }
            }
        }
        .buttonStyle(.pressScale)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// 取景器四角 L 型角标（26pt，白 65%，带一圈柔光）。
struct ViewfinderCorners: View {
    var color: Color = .white.opacity(0.65)

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let length = CSToken.viewfinderCorner
            Path { path in
                path.move(to: CGPoint(x: 0, y: length))
                path.addLine(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: length, y: 0))

                path.move(to: CGPoint(x: width - length, y: 0))
                path.addLine(to: CGPoint(x: width, y: 0))
                path.addLine(to: CGPoint(x: width, y: length))

                path.move(to: CGPoint(x: width, y: height - length))
                path.addLine(to: CGPoint(x: width, y: height))
                path.addLine(to: CGPoint(x: width - length, y: height))

                path.move(to: CGPoint(x: length, y: height))
                path.addLine(to: CGPoint(x: 0, y: height))
                path.addLine(to: CGPoint(x: 0, y: height - length))
            }
            .stroke(
                color,
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
            .shadow(color: .white.opacity(0.35), radius: 2)
        }
        .allowsHitTesting(false)
    }
}

/// 统一的时间格式：`yyyy-MM-dd HH:mm:ss`（与烧进水印的时间逐字一致）。
enum CSFormat {
    static let timestamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    static let minuteTimestamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    static let clock = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// `2026-12-15 10:43:46`
    static func timestamp(_ date: Date) -> String { date.formatted(timestamp) }

    /// `2026-12-15 10:43`
    static func minute(_ date: Date) -> String { date.formatted(minuteTimestamp) }

    /// `10:43`
    static func clock(_ date: Date) -> String { date.formatted(clock) }

    /// `12月15日`
    static func monthDay(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(components.month ?? 1)月\(components.day ?? 1)日"
    }

    /// `2026年12月`
    static func yearMonth(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: date)
        return "\(components.year ?? 2026)年\(components.month ?? 1)月"
    }

    /// `00:47` / `01:24`
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
