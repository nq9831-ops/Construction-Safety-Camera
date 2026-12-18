import SwiftUI

// MARK: - 颜色工具

extension Color {
    /// `0xRRGGBB` → `Color`。与 App 侧 `CSToken` 同一套数值。
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// 深浅两版色值 → 动态颜色（macOS 版，走 `NSColor` 动态提供者）。
    ///
    /// 数值与 App 侧 `SwiftUITokens.swift` 的 `Color(light:dark:)` 逐一对应；
    /// 那份文件绑了 UIKit，不能进 macOS target，因此这里按同一语义重写：
    /// 表面色深浅自适应，内容色两版共用。
    init(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

// MARK: - 设计令牌

/// 管理台设计令牌。色板与 App 侧 `CSToken` 同源（docs/design-proposal-v2.html），
/// 界面只引用这里的名字，不散写数值——两端改设计只各改各的这一处。
enum MSToken {
    // MARK: 表面色（深浅自适应）

    /// 页面底色：深 #000000 / 浅 #F2F2F7。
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

    // MARK: 内容色（两版共用）

    static let accent = Color(hex: 0x0A84FF)
    static let success = Color(hex: 0x30D158)
    static let danger = Color(hex: 0xFF453A)
    /// 品牌橙：主强调、栏目选中。
    static let orange = Color(hex: 0xFF6B00)
    static let amber = Color(hex: 0xFF9F0A)

    // MARK: 尺寸

    /// 卡片圆角，与 App 侧 `CSToken.cardRadius` 一致。
    static let cardRadius: CGFloat = 16
}

// MARK: - 通用组件

/// 毛玻璃卡片底衬（App 侧 `materialCard` 的 macOS 版）。
extension View {
    func msMaterialCard() -> some View {
        self
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MSToken.cardRadius, style: .continuous)
                    .strokeBorder(MSToken.separator, lineWidth: 1)
            )
    }
}
