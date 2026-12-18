import AVKit
import Combine
import CSCore
import SwiftUI
import UIKit

// MARK: - 手势数学

/// 手势规格里的两段式阻尼与锚点换算，集中在一处，避免 magic number 散落到视图里。
enum DetailGestureMath {
    /// 下拉关闭的跟手曲线：前段 1:1 跟手（规格⑤「整页跟随手指下移」），超过 260pt 后增益降到 22%。
    static func dismissDamped(_ y: CGFloat) -> CGFloat {
        let followLimit: CGFloat = 260
        guard y > followLimit else { return y }
        return followLimit + (y - followLimit) * 0.22
    }

    /// 平移越界的橡皮筋：出界后增益降到 18%，松手再弹回边界（规格③「拖出边界有阻尼回弹」）。
    /// limit ≤ 0 说明该轴内容比容器窄（就近居中），用重阻尼把拖动感压到最小。
    static func panDamped(_ value: CGFloat, limit: CGFloat) -> CGFloat {
        guard limit > 0 else { return value * 0.12 }
        if value > limit { return limit + (value - limit) * 0.18 }
        if value < -limit { return -limit + (value + limit) * 0.18 }
        return value
    }
}

/// 1× 状态下的下拉关闭手势，由分页容器（`CaptureDetailView` 的 ScrollView）统一挂载。
///
/// **不能挂在页面内容上**：页面里的 DragGesture 会抢在分页滚动之前接管每一次单指
/// 拖动，横向滑动就永远翻不了页（iOS 26/27 实测）。挂在容器上与滚动并行识别，
/// 只对「竖直向下」做出响应（规格⑤），横向位移照常交给分页（规格④）。
func pullDownDismissGesture(
    isActive: @autoclosure @escaping () -> Bool = true,
    onChange: @escaping (CGFloat) -> Void,
    onEnd: @escaping (_ offset: CGFloat, _ isFastFlick: Bool) -> Void
) -> some Gesture {
    DragGesture(minimumDistance: 8)
        .onChanged { value in
            guard isActive() else { return }
            let translation = value.translation
            guard translation.height > 0, translation.height > abs(translation.width) * 1.15 else { return }
            onChange(DetailGestureMath.dismissDamped(translation.height))
        }
        .onEnded { value in
            guard isActive() else { return }
            let translation = value.translation
            guard translation.height > 0, translation.height > abs(translation.width) * 1.15 else {
                onChange(0) // 未构成下拉：整页弹回
                return
            }
            // 速度用预测终点衡量：快速轻扫即使位移不大也应关闭
            onEnd(DetailGestureMath.dismissDamped(translation.height), value.predictedEndTranslation.height > 340)
        }
}

// MARK: - 图片页（可缩放）

/// 详情页图片视图：捏合 / 双击 / 平移 / 下拉关闭全部自绘（不引第三方）。
///
/// 手势规格（设计稿 ⑥ 手势规格表）：
/// ① 捏合 1×–8×，以捏合起点中点为锚，松手低于 1× 弹回；
/// ② 双击 1× ↔ 2.5×，以点击点为锚，spring 动画；
/// ③ 放大后单指 = 平移，越界阻尼回弹，此时不翻页（外层 scrollDisabled）；
/// ④ 1× 横向拖动交给外层 ScrollView 分页；
/// ⑤ 1× 竖直下拉整页跟手关闭——由外层分页容器识别，本视图不参与。
///
/// 单指平移手势**只在放大后启用**（`including:` 按缩放状态切换）：1× 时页面里不能留
/// 任何 DragGesture，否则它会抢在分页滚动之前接管拖动，左右滑动翻不了页。
///
/// 锚点换算基于变换恒等式：屏幕点 = 中心 + (基准坐标 - 中心) × scale + offset，
/// 其中 offset 是缩放后的平移量（不随缩放放大）。捏合过程中始终从「手势起点的冻结
/// 状态」推算，而不是逐事件累加——累加会因 clamp 截断产生漂移。
struct ZoomableImageView: View {
    let loader: ImageLoader
    let photo: Photo
    /// true = 水印成品；false = 原图。切换走同一条解密加载链路。
    let watermarked: Bool
    /// 水印重烧后外部递增，强制对同一 Photo 重新解码（重烧写回同一路径，缓存键不变）。
    var mediaVersion: Int = 0
    var onZoomChanged: (Bool) -> Void = { _ in }

    @State private var displayedImage: UIImage?
    @State private var isLoading = true
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    // 捏合起点的冻结基准
    @State private var pinchBaseScale: CGFloat = 1
    @State private var pinchBaseOffset: CGSize = .zero
    @State private var pinchActive = false
    // 平移起点的冻结基准
    @State private var panBaseOffset: CGSize = .zero
    @State private var panActive = false

    private var isZoomed: Bool { scale > 1.001 }
    private var taskKey: String { "\(photo.id)#\(watermarked ? "wm" : "orig")#\(mediaVersion)" }

    var body: some View {
        GeometryReader { proxy in
            let container = proxy.size
            let base = fittedSize(imageSize: displayedImage?.size ?? CGSize(width: 1, height: 1), in: container)
            ZStack {
                if let displayedImage {
                    Image(uiImage: displayedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: container.width, height: container.height)
                        .scaleEffect(scale)
                        .offset(offset)
                } else if !isLoading {
                    // 解密失败 / 文件缺失：如实占位，不惊扰拍摄流程
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 30))
                            .foregroundStyle(CSToken.text2)
                        Text("无法加载图像")
                            .font(.system(size: 13))
                            .foregroundStyle(CSToken.text2)
                    }
                }
                if isLoading {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: container.width, height: container.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { point in
                handleDoubleTap(at: point, container: container, base: base)
            }
            .highPriorityGesture(magnifyGesture(container: container, base: base))
            // 平移只在放大后启用：1× 时关闭本手势、保留上面的双击与捏合（`.subviews`）。
            .simultaneousGesture(
                panGesture(container: container, base: base),
                including: isZoomed ? .all : .subviews
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("detail.image")
        .accessibilityLabel("巡检影像")
        .task(id: taskKey) {
            isLoading = true
            let image = await loader.fullImage(for: photo, watermarked: watermarked)
            guard !Task.isCancelled else { return }
            displayedImage = image
            isLoading = false
        }
        .onAppear {
            // 缩略图同步可得：整图解密完成前先垫一张低清图，避免白屏闪烁
            if displayedImage == nil {
                displayedImage = loader.thumbnail(for: photo)
            }
        }
        .onChange(of: taskKey) { _, _ in
            // 换图（原图/水印切换、重烧）后回到 1×，避免旧缩放状态套在新图上
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                scale = 1
                offset = .zero
            }
        }
        // initial: true 让页面首次出现时也上报（分页容器销毁重建后清理父级的放大态记录）
        .onChange(of: isZoomed, initial: true) { _, newValue in
            onZoomChanged(newValue)
        }
    }

    // MARK: - 双击（规格②）

    private func handleDoubleTap(at point: CGPoint, container: CGSize, base: CGSize) {
        if isZoomed {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                scale = 1
                offset = .zero
            }
        } else {
            let target: CGFloat = 2.5
            // 双击只会发生在 1×：基准即 scale=1、offset=0
            let newOffset = clampedOffset(
                anchoredOffset(anchor: point, container: container, baseScale: 1, baseOffset: .zero, newScale: target),
                scale: target, container: container, base: base
            )
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                scale = target
                offset = newOffset
            }
        }
    }

    // MARK: - 捏合（规格①）

    private func magnifyGesture(container: CGSize, base: CGSize) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                if !pinchActive {
                    pinchActive = true
                    pinchBaseScale = scale
                    pinchBaseOffset = offset
                }
                // 下限不夹死：允许略微缩到 1× 以下，松手统一弹回（规格①后半句）
                let raw = pinchBaseScale * value.magnification
                let newScale = min(max(raw, 0.5), 8)
                scale = newScale
                // 以捏合起点的双指中点为锚：中点下的内容保持在屏幕同一位置
                offset = clampedOffset(
                    anchoredOffset(
                        anchor: value.startLocation, container: container,
                        baseScale: pinchBaseScale, baseOffset: pinchBaseOffset, newScale: newScale
                    ),
                    scale: newScale, container: container, base: base
                )
            }
            .onEnded { _ in
                pinchActive = false
                if scale < 1.001 {
                    // 松手低于 1×：弹回 1× 并居中
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                        scale = 1
                        offset = .zero
                    }
                }
            }
    }

    // MARK: - 放大后平移（规格③）

    /// 只在放大态启用（见 body 的 `including:`）。此时外层分页已 scrollDisabled，
    /// 单指位移全部用于平移；1× 的下拉关闭不在这里，见 `pullDownDismissGesture`。
    private func panGesture(container: CGSize, base: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if pinchActive { return } // 捏合进行中不响应单指位移
                guard scale > 1.001 else { return }
                if !panActive {
                    panActive = true
                    panBaseOffset = offset
                }
                let limit = panLimit(scale: scale, container: container, base: base)
                offset = CGSize(
                    width: DetailGestureMath.panDamped(panBaseOffset.width + value.translation.width, limit: limit.width),
                    height: DetailGestureMath.panDamped(panBaseOffset.height + value.translation.height, limit: limit.height)
                )
            }
            .onEnded { _ in
                guard panActive else { return }
                panActive = false
                // 越界部分阻尼回弹到边界
                let limit = panLimit(scale: scale, container: container, base: base)
                let target = CGSize(
                    width: min(max(offset.width, -limit.width), limit.width),
                    height: min(max(offset.height, -limit.height), limit.height)
                )
                if target != offset {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { offset = target }
                }
            }
    }

    // MARK: - 几何换算

    /// aspectFit 后图像在 1× 时的显示尺寸（缩放基准矩形）。
    private func fittedSize(imageSize: CGSize, in container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let fit = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: imageSize.width * fit, height: imageSize.height * fit)
    }

    /// scale 下允许的最大平移量：内容边缘到达容器边缘即停。
    private func panLimit(scale: CGFloat, container: CGSize, base: CGSize) -> CGSize {
        CGSize(
            width: max(0, (base.width * scale - container.width) / 2),
            height: max(0, (base.height * scale - container.height) / 2)
        )
    }

    /// 锚点换算：让锚点下的内容点在缩放前后保持在屏幕同一位置。
    /// 由恒等式 p = center + c·s + o 推出 o₁ = (p−center) − (p−center−o₀)·(s₁/s₀)。
    private func anchoredOffset(anchor: CGPoint, container: CGSize, baseScale: CGFloat, baseOffset: CGSize, newScale: CGFloat) -> CGSize {
        let k = newScale / max(baseScale, 0.0001)
        let ax = anchor.x - container.width / 2
        let ay = anchor.y - container.height / 2
        return CGSize(width: ax - (ax - baseOffset.width) * k, height: ay - (ay - baseOffset.height) * k)
    }

    private func clampedOffset(_ value: CGSize, scale: CGFloat, container: CGSize, base: CGSize) -> CGSize {
        let limit = panLimit(scale: scale, container: container, base: base)
        return CGSize(
            width: min(max(value.width, -limit.width), limit.width),
            height: min(max(value.height, -limit.height), limit.height)
        )
    }
}

// MARK: - 视频页

/// 视频页：解密 → 临时明文 → AVPlayer。生命周期完全交给 `VideoPlayerModel`：
/// `.task` 加载、`onDisappear` 立刻 stop（暂停并删临时明文文件，不留取证画面在盘上）。
struct VideoPageView: View {
    let loader: ImageLoader
    let photo: Photo
    /// 水印还在后台烧录中。烧完翻回 `false`，本页重新加载带水印版。
    var burnPending: Bool = false

    @StateObject private var model: VideoPlayerModel
    @State private var isPlaying = false

    init(
        loader: ImageLoader,
        photo: Photo,
        burnPending: Bool = false
    ) {
        self.loader = loader
        self.photo = photo
        self.burnPending = burnPending
        // StateObject 的闭包只在首次创建视图时执行：模型随页面存活，loader 是常量服务引用
        _model = StateObject(wrappedValue: VideoPlayerModel(loader: loader))
    }

    var body: some View {
        ZStack {
            Color.black
            if let player = model.player {
                VideoPlayer(player: player)
                    .onReceive(player.publisher(for: \.timeControlStatus)) { status in
                        // 播放态跟随系统播放器（含播完自动暂停），不自造状态机
                        isPlaying = status == .playing
                    }
            } else if model.isLoading {
                ProgressView().tint(.white)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 30))
                        .foregroundStyle(CSToken.text2)
                    Text("无法播放该视频")
                        .font(.system(size: 13))
                        .foregroundStyle(CSToken.text2)
                }
            }

            // 后台还在烧水印：先播原片，烧完自动换带水印版。
            if burnPending {
                HStack(spacing: 6) {
                    ProgressView().tint(CSToken.orange)
                    Text("水印烧录中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 12)
                .padding(.trailing, 14)
                .allowsHitTesting(false)
            }

            // 未播放时叠加毛玻璃播放按钮（规格：62pt）
            if model.player != nil, !isPlaying {
                Button {
                    model.player?.play()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 62, height: 62)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel("播放")
            }

            // 右下角时长角标
            if let duration = photo.durationSeconds {
                Text(CSFormat.duration(duration))
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 14)
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
        .task { await model.load(photo: photo) }
        // 后台烧录完成（burnPending 翻回 false）：换播带水印版。
        .onChange(of: burnPending) { _, pending in
            if !pending { Task { await model.load(photo: photo) } }
        }
        .onDisappear { model.stop() }
    }
}
