import LocalAuthentication
import SwiftUI

/// Face ID / 设备密码启动锁。
///
/// 只在**冷启动**时验证；切后台再回来不重验（现场反复掏手机，每次都要刷脸
/// 会把快拍拖成慢拍）。策略用 `.deviceOwnerAuthentication`：Face ID 失败或不可用时
/// 自动回退到设备密码，不会把人锁在自己的手机外。
@MainActor
final class AppLock: ObservableObject {
    @Published private(set) var isLocked: Bool

    init(enabled: Bool) {
        isLocked = enabled
    }

    /// 解锁。成功才放行；失败留在锁屏页，可再次点击重试。
    func unlock() async {
        guard await Self.authenticate(reason: "解锁安全影像，查看本机取证台账") else { return }
        isLocked = false
    }

    /// 一次身份验证。设置页开启「启动解锁」时也用它先验一次再落开关。
    /// `evaluatePolicy` 的 async 重载自己会跳到后台线程，不需要再包一层队列。
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "使用设备密码"
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: reason
        )) ?? false
    }
}

/// 锁屏页：黑底、锁图标、一个解锁按钮。内容区在它后面完全不可见。
struct LockScreenView: View {
    @EnvironmentObject private var lock: AppLock

    var body: some View {
        ZStack {
            CSToken.bg.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(CSToken.orange)
                    .accessibilityIdentifier("lock.icon")

                Text("安全影像")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(CSToken.text)
                Text("取证数据已加密，仅本机可查看")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)

                Button {
                    Task { await lock.unlock() }
                } label: {
                    Label("面容 ID 或密码解锁", systemImage: "faceid")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 50)
                        .background(CSToken.orange, in: Capsule())
                }
                .buttonStyle(.pressScale)
                .padding(.top, 16)
                .accessibilityIdentifier("lock.unlock")
            }
        }
        // 锁屏是取证 App 的黑场门面：钉住深色，浅色 App 主题下同样黑底。
        .preferredColorScheme(.dark)
        .task { await lock.unlock() }
    }
}
