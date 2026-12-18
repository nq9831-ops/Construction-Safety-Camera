import SwiftUI
import CSCore

// MARK: - 水印实时预览（所见即所得）

/// 成片画幅里的水印文字叠层。
///
/// 行文本 / 字号 / 行高 / 内边距全部由调用方按 CSCore 的同源公式算好传进来
/// （`CaptureIngest.fields` → `resolvedLineTexts` → `WatermarkPreviewMetrics`），
/// 本视图只负责画——预览与成图同源的关键就是这里**没有任何自己的排版逻辑**：
/// 底衬宽度、文字内缩、状态行高、贴边方向与边距都逐项照 `WatermarkRenderer` 的公式。
///
/// 这个视图必须与**成片画面同尺寸**地摆进取景器（成片按比例完整显示、四周留黑边）。
/// 它的坐标系就是成片坐标系：贴着本视图的边缘，就是贴着成片的边缘。
struct WatermarkPreviewOverlay: View {
    let statusTitle: String
    let lines: [String]
    let metrics: WatermarkPreviewMetrics
    /// 成片文字颜色（`#RRGGBB`），与渲染器取同一个值。
    var textColorHex: String = WatermarkLayout.defaultTextColorHex
    /// 防伪二维码在画幅里的位置。成片一定带二维码，预览如实占位。
    var qrFrame: CGRect?
    /// 定位小地图在画幅里的位置；没有瓦片时为 nil（成片里同样不画）。
    var mapFrame: CGRect?

    /// 块高 = 状态行高 + 行数 × 行高，与渲染器的 `blockHeight` 同公式。
    private var blockHeight: CGFloat {
        metrics.statusLineHeight + CGFloat(lines.count) * metrics.lineHeight
    }

    var body: some View {
        ZStack(alignment: metrics.position == .top ? .topLeading : .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
                // 首行状态大字：字号 = 字段字号 × 2、加粗、橙金渐变（与成图同一公式）
                Text(statusTitle)
                    .font(.system(size: max(metrics.statusFontSize, 1), weight: .bold))
                    .gradientText(CSToken.statusGradient)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: metrics.maxLineWidth, height: metrics.statusLineHeight, alignment: .leading)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: max(metrics.fontSize, 1)))
                        .foregroundStyle(Color(hexString: textColorHex) ?? .white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: metrics.maxLineWidth, height: metrics.lineHeight, alignment: .leading)
                }
            }
            .padding(.horizontal, metrics.textInset)
            .frame(width: metrics.backdropWidth, height: blockHeight, alignment: .leading)
            // 底衬：宽度铺满画幅可用宽度，不透明度与圆角同成图。
            .background {
                if metrics.backdropOpacity > 0, blockHeight > 0 {
                    RoundedRectangle(cornerRadius: min(WatermarkLayout.cornerRadius, blockHeight / 2), style: .continuous)
                        .fill(Color.black.opacity(metrics.backdropOpacity))
                }
            }
            // 贴边方向与边距 = 渲染器：画幅宽的同一比例 inset，贴 `position` 指定的一侧。
            .padding(.leading, metrics.horizontalInset)
            .padding(metrics.position == .top ? .top : .bottom, metrics.horizontalInset)

            if let qrFrame {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(.white)
                    .frame(width: qrFrame.width, height: qrFrame.height)
                    .overlay {
                        Image(systemName: "qrcode")
                            .font(.system(size: qrFrame.width * 0.7, weight: .medium))
                            .foregroundStyle(.black.opacity(0.85))
                    }
                    .position(x: qrFrame.midX, y: qrFrame.midY)
            }
            if let mapFrame {
                RoundedRectangle(cornerRadius: min(WatermarkLayout.cornerRadius, mapFrame.width / 2), style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: mapFrame.width, height: mapFrame.height)
                    .overlay {
                        Image(systemName: "map")
                            .font(.system(size: mapFrame.width * 0.5, weight: .medium))
                            .foregroundStyle(.black.opacity(0.6))
                    }
                    .position(x: mapFrame.midX, y: mapFrame.midY)
            }
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    /// `#RRGGBB` → `Color`；格式不对返回 nil（调用方自行兜底）。
    init?(hexString: String) {
        guard let normalized = WatermarkLayout.normalizedHexColor(hexString),
              let value = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
        self.init(hex: value)
    }
}

// MARK: - 三分网格

/// 构图辅助：水平 / 垂直三分线，白色 30%。
struct GridOverlay: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                let width = proxy.size.width
                let height = proxy.size.height
                path.move(to: CGPoint(x: width / 3, y: 0))
                path.addLine(to: CGPoint(x: width / 3, y: height))
                path.move(to: CGPoint(x: width * 2 / 3, y: 0))
                path.addLine(to: CGPoint(x: width * 2 / 3, y: height))
                path.move(to: CGPoint(x: 0, y: height / 3))
                path.addLine(to: CGPoint(x: width, y: height / 3))
                path.move(to: CGPoint(x: 0, y: height * 2 / 3))
                path.addLine(to: CGPoint(x: width, y: height * 2 / 3))
            }
            .stroke(.white.opacity(0.3), lineWidth: 0.8)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 水平仪

/// 画面中央一条随机身倾角旋转的横线：|倾角| < 1.5° 变黄提示「已水平」。
/// 倾角读 `OrientationController.rollDegrees`——同一个传感器顺带给出，不用另开服务。
struct LevelIndicator: View {
    let rollDegrees: CGFloat

    private var isLevel: Bool { abs(rollDegrees) < 1.5 }

    var body: some View {
        Capsule()
            .fill(isLevel ? CSToken.yellow : .white.opacity(0.85))
            .frame(width: 150, height: 2)
            .shadow(color: .black.opacity(0.4), radius: 1)
            .rotationEffect(.degrees(rollDegrees))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

// MARK: - 对焦框

/// 点按对焦的黄色圆角方框，72pt，位置由预览层换算的 layerPoint 给出。
struct FocusBoxView: View {
    let point: CGPoint

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(CSToken.yellow, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .shadow(color: .black.opacity(0.35), radius: 2)
            .position(point)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

// MARK: - 录制状态条

/// 录像中显示在快门上方：红点脉冲（1.2s 周期）+ 计时胶囊 + 暂停 / 继续。
struct RecordingBar: View {
    let seconds: Int
    let isPaused: Bool
    var onPauseToggle: () -> Void

    @State private var blink = false

    var body: some View {
        HStack(spacing: 10) {
            // 红点以 1.2 秒周期脉冲闪烁：录像中的「生命信号」
            Circle()
                .fill(CSToken.recordingRed)
                .frame(width: 9, height: 9)
                .opacity(blink ? 1 : 0.25)
                .animation(
                    LaunchFlags.isUITest ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true),
                    value: blink
                )
            Text(CSFormat.duration(TimeInterval(seconds)))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
            Button(action: onPauseToggle) {
                Image(systemName: isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(CSToken.yellow)
                    .frame(width: 30, height: 30)
                    .cameraGlass(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressScale)
            .accessibilityLabel(isPaused ? "继续录像" : "暂停录像")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .cameraGlass(Capsule())
        .onAppear { blink = true }
    }
}
