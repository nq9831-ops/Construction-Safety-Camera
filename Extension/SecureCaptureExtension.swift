import AVKit
import LockedCameraCapture
import SwiftUI

/// 锁屏 / 相机键直启的取证扩展。
///
/// 系统对这类扩展有两条硬性要求（见 Apple「Creating a camera experience for the Lock Screen」）：
/// 启动后必须有**活跃的相机会话**，且相机视图必须挂 `AVCaptureEventInteraction` 处理硬件按键；
/// 两者缺一，扩展会在启动后立刻被系统终止。另外扩展**不能联网、不能读写 App Group**，
/// 被挂起时其容器目录会被系统清空——所以拍下的照片只能写进 `session.sessionContentURL`，
/// 由主 App 通过 `sessionContentUpdates` 及时搬走并加密入库。
@main
struct SecureCaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            SecureCaptureView(session: session)
        }
    }
}

/// 扩展界面：全屏取景 + 手电 + 快门 + 「完成，去入库」。
///
/// 与主 App 共用同一份相机管线（`CameraSession` / `CameraPreview`），取景、对焦、
/// 闪光与主 App 完全一致，避免两套实现各自漂移。
struct SecureCaptureView: View {
    let session: LockedCameraCaptureSession

    @StateObject private var camera = CameraSession()
    @State private var capturedCount = 0
    @State private var errorMessage: String?
    @State private var isOpeningApp = false
    @State private var focusPoint: CGPoint?
    @State private var eventInteraction: AVCaptureEventInteraction?

    private let impact = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(
                camera: camera,
                attachInteractions: { view in
                    // 系统要求相机视图必须挂 AVCaptureEventInteraction，否则扩展会被立刻终止。
                    // 扩展的部署目标是 18.0，这里不需要再做可用性判断。
                    if let eventInteraction {
                        view.addInteraction(eventInteraction)
                    }
                },
                onTap: { layerPoint, devicePoint in
                    focusPoint = layerPoint
                    camera.focusAndExpose(atDevicePoint: devicePoint)
                }
            )
            .ignoresSafeArea()

            if let focusPoint {
                FocusIndicator(position: focusPoint)
            }

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                }
                bottomBar
            }
        }
        .task {
            // 先建事件交互再启动会话：系统检查的是「相机视图 + 硬件按键处理」两者同时存在。
            eventInteraction = makeEventInteraction()
            await camera.start()
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack {
            Label("安全取证", systemImage: "camera.viewfinder")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            if capturedCount > 0 {
                Text("已拍 \(capturedCount) 张")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        HStack(spacing: 40) {
            Button {
                camera.setTorch(on: !camera.torchOn)
            } label: {
                Image(systemName: camera.torchOn ? "bolt.fill" : "bolt.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(camera.torchOn ? CSToken.yellow : .white)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.pressScale)
            .disabled(camera.lens.supportsFlash == false)
            .accessibilityLabel("手电筒")
            .accessibilityIdentifier("extension.torch")

            shutterButton

            Button {
                Task { await openApp() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 18, weight: .semibold))
                    Text("去入库")
                        .font(.system(size: 10))
                }
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.pressScale)
            .disabled(isOpeningApp)
            .accessibilityLabel("完成并回到主 App 入库")
            .accessibilityIdentifier("extension.done")
        }
        .padding(.bottom, 28)
    }

    private var shutterButton: some View {
        let isEnabled = camera.state == .running && !camera.isCapturingPhoto
        return Button {
            Task { await capture() }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(isEnabled ? CSToken.orange : CSToken.shutterDisabledRing, lineWidth: 4)
                Circle()
                    .fill(isEnabled ? Color.white : CSToken.shutterDisabledCore)
                    .padding(6)
            }
            .frame(width: 76, height: 76)
            .shadow(color: CSToken.orange.opacity(0.55), radius: isEnabled ? 18 : 0)
        }
        .buttonStyle(.pressScale(0.9))
        .disabled(!isEnabled)
        .accessibilityLabel("拍照")
        .accessibilityIdentifier("extension.shutter")
    }

    // MARK: - 动作

    private func makeEventInteraction() -> AVCaptureEventInteraction {
        // 硬件相机键 / 音量键：主操作拍照，次操作开关手电。回调线程不确定，统一切回主线程。
        AVCaptureEventInteraction(
            primary: { _ in
                Task { @MainActor in await capture() }
            },
            secondary: { _ in
                Task { @MainActor in camera.setTorch(on: !camera.torchOn) }
            }
        )
    }

    private func capture() async {
        guard camera.state == .running, !camera.isCapturingPhoto else { return }
        impact.impactOccurred()
        do {
            let data = try await camera.capturePhoto()
            let url = session.sessionContentURL
                .appendingPathComponent("locked-\(UUID().uuidString).jpg")
            try data.write(to: url, options: [.atomic])
            capturedCount += 1
            errorMessage = nil
        } catch {
            // 没拍成不假装成功：把原因写在界面上，用户可以再按一次。
            errorMessage = "拍摄失败：\(error.localizedDescription)"
        }
    }

    /// 回到主 App。系统会先要求用户解锁；解锁失败是常见错误，如实提示而不是静默。
    private func openApp() async {
        isOpeningApp = true
        defer { isOpeningApp = false }
        let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
        do {
            try await session.openApplication(for: activity)
        } catch {
            errorMessage = "无法打开主 App：\(error.localizedDescription)"
        }
    }
}

/// 点按对焦时的黄色对焦框，1.2 秒后自动消失。
private struct FocusIndicator: View {
    let position: CGPoint
    @State private var isHidden = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(CSToken.yellow, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .position(position)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(false)
            .task {
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(.easeOut(duration: 0.2)) { isHidden = true }
            }
    }
}
