import SwiftUI
import UIKit
import CSCore

// MARK: - CameraScreen 的手势 / 拍摄动作 / 对焦

extension CameraScreen {
    // MARK: - 手势

    /// 捏合变焦：手势开始记下基准，过程中「基准 × magnification」，不累计
    /// （MagnifyGesture 的 magnification 每次手势都从 1 开始）。
    var zoomPinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard isCameraReady else { return }
                if !isPinching {
                    isPinching = true
                    pinchBaseZoom = camera.zoom
                }
                camera.setZoom(pinchBaseZoom * value.magnification)
            }
            .onEnded { _ in isPinching = false }
    }

    // MARK: - 动作

    /// 手指按下快门：立刻发起拍摄（零快门延迟取的是此刻的预览帧），并给出快门反馈。
    func shutterPressed() {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording, !isCountingDown else { return }
        // 定时拍摄在松手时才启动倒计时，不在按下时偷拍一张。
        guard timerSeconds <= 0 else { return }
        triggerHaptic()
        flashShutter()
        let token = UUID()
        shutterPressCaptureId = token
        capturePhoto(quick: profile.quickCaptureEnabled, pressToken: token)
    }

    /// 按住满 0.3 秒：转为录像，按下时拍的那张作废——长按录像不会多出一张照片。
    func shutterHoldRecognized() {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording, !isCountingDown else { return }
        if let token = shutterPressCaptureId {
            discardedPressCaptures.insert(token)
            shutterPressCaptureId = nil
        }
        // 那张作废了，按下时的白闪也一并收掉。
        shutterFlashOpacity = 0
        shutterHeldForRecording = true
        triggerHaptic()
        startRecording()
    }

    /// 手指松开：录像中 → 停止并进确认页；倒计时中 → 取消；设了定时 → 启动倒计时。
    /// 普通短按什么都不用做——照片在按下时已经拍了。
    func shutterReleased() {
        defer { shutterHeldForRecording = false }
        if camera.isRecording {
            stopRecordingToConfirm()
            return
        }
        // 按住转成了录像、但录像还没真正开始就松了手：记下来，等它一开始就丢弃，
        // 不留一段没人管的录像（见 `startRecording`）。
        if shutterHeldForRecording {
            stopRecordingWhenStarted = true
            return
        }
        if isCountingDown {
            cancelCountdown()
            return
        }
        guard isCameraReady, !itemMissingRequired, timerSeconds > 0 else { return }
        triggerHaptic()
        startCountdown()
    }

    /// 快门白闪：按下瞬间的视觉反馈，与系统相机一致。
    private func flashShutter() {
        guard !LaunchFlags.isUITest else { return }
        shutterFlashOpacity = 0.55
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.22)) { shutterFlashOpacity = 0 }
        }
    }

    func quickTapped() {
        guard canQuickOrRecord else { return }
        triggerHaptic()
        capturePhoto(quick: true)
    }

    func toggleRecordButton() {
        guard canQuickOrRecord else { return }
        if camera.isRecording {
            stopRecordingToConfirm()
        } else {
            triggerHaptic()
            startRecording()
        }
    }

    /// 拍照并按模式分流。`pressToken` 非空表示这张是「快门按下」时发起的：
    /// 按下后如果转成了录像，这张作废（见 `shutterHoldRecognized`）。
    private func capturePhoto(quick: Bool, pressToken: UUID? = nil) {
        guard isCameraReady, !itemMissingRequired, !camera.isRecording else { return }
        // 确认页模式一次只收一张：确认页弹出前连按两下，第二张会顶掉第一张的确认。
        // 快拍模式允许连拍——相机层最多 3 张同时在途，处理不过来的由它回 busy。
        if !quick, camera.isCapturingPhoto { return }
        if pressToken == nil { triggerHaptic() }
        // 快门时刻冻结上下文。必须在发起拍摄**之前**取：零快门延迟的照片时间戳早于
        // 系统回调返回的时刻，等拿到字节再取，记下的时间会晚于真实曝光。
        let draft = makeDraft(capturedAt: TimeSync.now(), isArchived: true)
        Task {
            do {
                let data = try await camera.capturePhoto()
                if let pressToken, discardedPressCaptures.remove(pressToken) != nil { return }
                if pressToken != nil { shutterPressCaptureId = nil }
                if quick {
                    try await quickArchive(data, draft: draft)
                    thumbnailTick += 1
                } else {
                    pendingPhoto = PendingPhoto(data: data, draft: draft)
                }
            } catch CameraSessionError.busy {
                // 连拍快过了处理速度（在途已满），这一下没拍上。弹窗会打断拍摄，
                // 改用一下较重的震动如实提示。
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    /// 快拍：直接入库归档，不进确认页；失败弹 alert。
    /// 入库走后台流水线——哈希、加密、水印渲染都不占主线程，拍完界面照常响应。
    private func quickArchive(_ data: Data, draft: CaptureDraft) async throws {
        let layout = CaptureIngest.layout(for: profile, statusTitle: draft.statusTitle)
        _ = try await env.ingest.ingestPhotoInBackground(data, draft: draft, layout: layout, in: env.context)
        env.save()
        showArchivedToastForAWhile()
    }

    private func startRecording() {
        guard canStartRecording else { return }
        Task {
            do {
                // 录像参数跟随用户设置：4K 与静音
                try await camera.startRecording(fourK: profile.video4KEnabled, muted: profile.micMuted)
                if stopRecordingWhenStarted {
                    // 手指比录像启动先松开：这段录像不到零点几秒，没有取证价值，
                    // 直接丢弃，不进确认页、也不报「录像太短」。
                    stopRecordingWhenStarted = false
                    camera.cancelRecording()
                }
            } catch {
                stopRecordingWhenStarted = false
                alertMessage = error.localizedDescription
            }
        }
    }

    private func stopRecordingToConfirm() {
        guard !isStoppingRecording, camera.isRecording else { return }
        isStoppingRecording = true
        Task {
            do {
                let video = try await camera.stopRecording()
                pendingVideo = PendingVideo(
                    url: video.url,
                    duration: video.duration,
                    draft: makeDraft(capturedAt: TimeSync.now(), isArchived: true)
                )
            } catch {
                alertMessage = error.localizedDescription
            }
            isStoppingRecording = false
        }
    }

    private func startCountdown() {
        guard timerSeconds > 0 else { return }
        countdownRemaining = timerSeconds
        countdownTask?.cancel()
        countdownTask = Task {
            while !Task.isCancelled, let current = countdownRemaining, current > 1 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                countdownRemaining = (countdownRemaining ?? 1) - 1
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            countdownRemaining = nil
            triggerHaptic()
            capturePhoto(quick: profile.quickCaptureEnabled)
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    private func showArchivedToastForAWhile() {
        showArchivedToast = true
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            showArchivedToast = false
        }
    }

    func triggerHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - 对焦（需求 21）

    func handleFocusTap(layerPoint: CGPoint, devicePoint: CGPoint) {
        guard isCameraReady else { return }
        camera.focusAndExpose(atDevicePoint: devicePoint)
        focusDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            focusPoint = layerPoint
            focusBoxOpacity = 1
        }
        focusDismissTask = Task { await dismissFocusWhenSettled() }
    }

    /// `isAdjustingFocus` 归 false 后停留 1.2 秒淡出，并恢复连续自动对焦。
    private func dismissFocusWhenSettled() async {
        while camera.isAdjustingFocus, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.35)) {
            focusBoxOpacity = 0
        }
        camera.resetFocusIfFocused()
    }
}
