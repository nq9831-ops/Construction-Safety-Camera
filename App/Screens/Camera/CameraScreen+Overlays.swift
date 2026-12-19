import SwiftUI
import UIKit
import CSCore

// MARK: - CameraScreen 的取景叠层 / 状态占位 / 倒计时 / 轻提示

extension CameraScreen {
    // MARK: - 相机状态占位（需求 1）

    @ViewBuilder func stateOverlay(photoRect: CGRect) -> some View {
        switch camera.state {
        case .idle, .configuring:
            ProgressView().controlSize(.large).tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            // 模拟器 / 无摄像头设备：占位不崩溃，页面其余部分照常。提示落在成片画幅的正中。
            VStack(spacing: 10) {
                Image(systemName: "video.slash")
                    .font(.system(size: 40))
                    .foregroundStyle(CSToken.text2)
                Text("无可用摄像头")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: photoRect.width, height: photoRect.height)
            .position(x: photoRect.midX, y: photoRect.midY)
        case .interrupted(let reason):
            // 来电 / 其他App占用摄像头 / 多任务分屏等临时中断：与 `.failed` 区分开——
            // 不给“去设置”按钮，用转圈暗示会自动恢复，不需要用户动手处理。
            VStack(spacing: 12) {
                ProgressView().controlSize(.large).tint(.white)
                Text(reason)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Text("相机会自动恢复")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
            }
            .frame(width: photoRect.width, height: photoRect.height)
            .position(x: photoRect.midX, y: photoRect.midY)
        case .failed(let reason):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36))
                    .foregroundStyle(CSToken.amber)
                Text(reason)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("去设置")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .frame(minHeight: 44)
                        .background(CSToken.orange, in: Capsule())
                }
                .buttonStyle(.pressScale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .running:
            EmptyView()
        }
    }
    // MARK: - 取景叠层（网格 / 水平仪 / 角标 / 水印预览 / 对焦框）

    /// 全部叠层都画在成片画幅（`photoRect`）之内：网格、水平仪、角标、水印预览
    /// 的边界就是成片的边界。
    func finderOverlays(photoRect: CGRect) -> some View {
        ZStack {
            if gridEnabled {
                GridOverlay()
                    .frame(width: photoRect.width, height: photoRect.height)
                    .position(x: photoRect.midX, y: photoRect.midY)
            }
            if levelEnabled {
                LevelIndicator(rollDegrees: orientation.rollDegrees)
                    .frame(width: photoRect.width, height: photoRect.height)
                    .position(x: photoRect.midX, y: photoRect.midY)
            }
            ViewfinderCorners()
                .frame(width: photoRect.width, height: photoRect.height)
                .position(x: photoRect.midX, y: photoRect.midY)
            watermarkPreview(photoRect: photoRect)
            if let focusPoint {
                FocusBoxView(point: focusPoint)
                    .opacity(focusBoxOpacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    /// 水印实时预览：画在成片画幅里，与成图渲染器逐项同源。
    ///
    /// 字号、行高、内边距来自 `WatermarkPreviewMetrics(layout:imageSize:displaySize:)`
    /// ——与入库时的 `scaledForImageWidth` 同一次放大、再按显示比例缩小；
    /// 行数截断、文字内缩、底衬宽度、贴边方向与二维码 / 小地图的位置也都是渲染器的公式。
    /// 取景器按成片比例完整显示，所以预览贴着画幅边缘 = 成片贴着照片边缘。
    private func watermarkPreview(photoRect: CGRect) -> some View {
        let draft = previewDraft
        let layout = CaptureIngest.layout(for: profile, statusTitle: draft.statusTitle)
        let fields = env.ingest.fields(for: draft, fieldOrder: layout.fieldOrder)
        let imageSize = camera.photoPixelSize
        let metrics = WatermarkPreviewMetrics(layout: layout, imageSize: imageSize, displaySize: photoRect.size)
        let lines = Array(
            layout.resolvedLineTexts(for: fields)
                .prefix(metrics.maxVisibleLines(canvasHeight: photoRect.height, hasStatusLine: true))
        )

        // 二维码与定位小地图：落点公式与渲染器同源。画布坐标原点在左下，这里换到左上。
        let inset = layout.scaledForImageWidth(imageSize.width)
            .resolvedHorizontalInset(forWidth: imageSize.width)
        let ratio = imageSize.width > 0 ? photoRect.width / imageSize.width : 0
        func toDisplay(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.minX * ratio,
                y: (imageSize.height - rect.maxY) * ratio,
                width: rect.width * ratio,
                height: rect.height * ratio
            )
        }
        let qrFrame = QRCodeRenderer.frame(
            inCanvasOf: imageSize, watermarkPosition: layout.position, inset: inset
        )
        // 小地图：没有瓦片（定位不可用 / 未开启）时成片里不画，预览同样不画。
        let mapFrame = previewDraft.mapTile == nil ? nil : QRCodeRenderer.miniMapFrame(
            inCanvasOf: imageSize, watermarkPosition: layout.position, inset: inset
        )
        return WatermarkPreviewOverlay(
            statusTitle: layout.resolvedStatusTitle ?? draft.statusTitle,
            lines: lines,
            metrics: metrics,
            textColorHex: layout.resolvedTextColorHex,
            qrFrame: toDisplay(qrFrame),
            mapFrame: mapFrame.map(toDisplay)
        )
        .frame(width: photoRect.width, height: photoRect.height)
        .position(x: photoRect.midX, y: photoRect.midY)
    }
    // MARK: - 倒计时与轻提示

    @ViewBuilder var countdownOverlay: some View {
        if let remaining = countdownRemaining {
            Text("\(remaining)")
                .font(.system(size: CSToken.countdownSize, weight: .bold))
                .foregroundStyle(Color(hex: 0xFFE9D6))
                .shadow(color: CSToken.orange.opacity(0.9), radius: 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder var toastOverlay: some View {
        if showArchivedToast {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(CSToken.success)
                Text("已归档")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .cameraGlass(Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }
}
