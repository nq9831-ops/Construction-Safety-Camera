import SwiftUI
import CSCore

// MARK: - 设置行通用组件
//
// 设置页所有行共用「左侧 29pt 彩色玻璃图标块 + 标题」的骨架（设计稿 ⑦）。
// 标题给高布局优先级：375pt 宽下右侧值放不下时先截值、不截题，行不溢出。

/// 图标 + 标题组合。
struct SettingsRowLabel: View {
    let color: Color
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBlock(color: color, systemImage: symbol)
            Text(title)
                .foregroundStyle(CSToken.text)
                .lineLimit(1)
                .layoutPriority(1)
        }
    }
}

/// 开关行。开关用系统绿（与设计稿的系统设置同款开关一致），
/// 绑定由调用方提供——普通项直接绑 profile 字段，Face ID 用带验证逻辑的自定义绑定。
struct SettingsToggleRow: View {
    let color: Color
    let symbol: String
    let title: String
    let identifier: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowLabel(color: color, symbol: symbol, title: title)
        }
        .tint(CSToken.success)
        .accessibilityIdentifier(identifier)
    }
}

/// 值行：右侧灰色值（可省）+ 可选 chevron。给 action 时整行可点并带按压反馈。
struct SettingsValueRow: View {
    let color: Color
    let symbol: String
    let title: String
    var value: String? = nil
    var showChevron: Bool = false
    let identifier: String
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier(identifier)
        } else {
            content
                .accessibilityIdentifier(identifier)
        }
    }

    private var content: some View {
        HStack(spacing: 12) {
            SettingsRowLabel(color: color, symbol: symbol, title: title)
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                Text(value)
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.trailing)
            }
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.text2.opacity(0.6))
            }
        }
        .contentShape(Rectangle())
    }
}
