import SwiftUI
import CSCore

/// 首次运行的四页使用引导（设置页「使用引导」也会重放同一份）。
///
/// 结构遵照 HIG 分页引导：`TabView(.page)` 负责滑动翻页，页点自绘
/// （系统 `.page` 样式的页点不响应点按，自绘才能满足「点页点也能跳页」）。
/// 布局全部弹性、不写死任何超过屏幕的高度，375×667 可完整放下。
struct OnboardingView: View {
    /// 看完或跳过：调用方负责持久化并撤下引导层。
    var onFinish: () -> Void

    @State private var page = 0

    // MARK: 页面内容

    private struct Page: Identifiable {
        let symbol: String
        let tint: Color
        let title: String
        let text: String
        var id: String { title }
    }

    private let pages: [Page] = [
        Page(
            symbol: "camera.viewfinder",
            tint: CSToken.accent,
            title: "只允许实拍",
            text: "影像只能来自现场拍摄或锁屏快拍，不支持从相册导入；\n时间、地点即时写入水印。"
        ),
        Page(
            symbol: "square.grid.3x3",
            tint: CSToken.orange,
            title: "九栏目即分类",
            text: "拍摄时选好栏目，常用检查项一点即填，\n归档整理零负担。"
        ),
        Page(
            symbol: "doc.richtext",
            tint: CSToken.yellow,
            title: "水印与归档",
            text: "工程状态、工程、地点、天气自动写入水印；\n拍摄记录可离线导出 PDF 项目包。"
        ),
        Page(
            symbol: "lock.shield",
            tint: CSToken.success,
            title: "数据只在本机",
            text: "影像 AES 加密存储在本机，\n可开启 Face ID 启动锁。"
        ),
    ]

    private var isLastPage: Bool { page == pages.count - 1 }

    // MARK: 界面

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Button {
                    onFinish()
                } label: {
                    Text("跳过")
                        .font(.system(size: 15))
                        .foregroundStyle(CSToken.text2)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("onboarding.skip")
            }
            .padding(.horizontal, 12)

            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, item in
                    pageContent(item)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut(duration: 0.25), value: page)

            pageDots
                .padding(.top, 4)
                .padding(.bottom, 6)
        }
        .background(CSToken.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            primaryButton
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
    }

    /// 单页：大图标色块 + 渐变大标题 + 两行说明。居中排布，随屏高弹性伸缩。
    private func pageContent(_ item: Page) -> some View {
        VStack(spacing: 20) {
            Spacer(minLength: 8)
            Image(systemName: item.symbol)
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 104, height: 104)
                .background(item.tint, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                )
                .accessibilityHidden(true)
            Text(item.title)
                .font(.system(size: 30, weight: .bold))
                .gradientText(CSToken.largeTitleGradient)
                .multilineTextAlignment(.center)
            Text(item.text)
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text2)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
                .padding(.horizontal, 32)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
    }

    /// 自绘页点：实心长胶囊为当前页；点按任意页点直接跳页（含动画）。
    /// 颜色跟随主题的文字色——写死白色在浅色模式的底色上几乎看不见。
    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(pages.indices, id: \.self) { index in
                Capsule()
                    .fill(index == page ? CSToken.text : CSToken.text.opacity(0.22))
                    .frame(width: index == page ? 20 : 7, height: 7)
                    .contentShape(Capsule())
                    .onTapGesture {
                        guard index != page else { return }
                        withAnimation(.easeInOut(duration: 0.25)) { page = index }
                    }
                    .accessibilityLabel("第\(index + 1)页")
                    .accessibilityIdentifier("onboarding.dot.\(index)")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: page)
        .frame(height: 20)
    }

    /// 底部主按钮：前三页「继续」翻页，最后一页「开始使用」收尾。
    private var primaryButton: some View {
        Button {
            if isLastPage {
                onFinish()
            } else {
                withAnimation(.easeInOut(duration: 0.25)) { page += 1 }
            }
        } label: {
            Text(isLastPage ? "开始使用" : "继续")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(CSToken.categorySelectedGradient, in: Capsule())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier(isLastPage ? "onboarding.finish" : "onboarding.next")
    }
}
