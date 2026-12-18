import SwiftUI
import UIKit

/// 一条开屏广告素材。
struct SplashAd: Sendable, Equatable {
    let id: String
    let image: UIImage?
    /// 最长展示秒数；到点自动消失。
    let displaySeconds: TimeInterval
    /// 点击跳转地址（可选）。不合法的地址不会被打开。
    let tapURL: URL?
}

/// 开屏广告的数据源。本仓库**不实现任何具体 provider**，也不接任何广告 SDK——
/// 这里只留接口：将来接入时给 `SplashAdService.shared.provider` 赋值即可。
protocol SplashAdProviding: Sendable {
    func fetchAd() async -> SplashAd?
}

/// 开屏广告服务。`provider == nil` 时 `currentAd()` 立刻返回 `nil`，
/// 启动路径上不多一次等待、不多一次网络请求——零开销直通。
@MainActor
final class SplashAdService: ObservableObject {
    static let shared = SplashAdService()

    var provider: SplashAdProviding?

    func currentAd() async -> SplashAd? {
        guard let provider else { return nil }
        return await provider.fetchAd()
    }
}

/// 开屏广告层：全屏素材，到点或点击右上角关闭即消失。
struct SplashAdView: View {
    let ad: SplashAd
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CSToken.bg.ignoresSafeArea()
            if let image = ad.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .onTapGesture(perform: openLink)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.pressScale)
            .padding(.trailing, 16)
            .padding(.top, 8)
            .accessibilityIdentifier("splash.close")
        }
        // 开屏黑场与素材白字：钉住深色，浅色 App 主题下不变。
        .preferredColorScheme(.dark)
        .task {
            try? await Task.sleep(for: .seconds(ad.displaySeconds))
            onDismiss()
        }
    }

    private func openLink() {
        guard let url = ad.tapURL, let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return }
        UIApplication.shared.open(url)
    }
}
