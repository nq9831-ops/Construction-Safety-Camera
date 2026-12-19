import AVFoundation
import AVKit
import CoreMedia
import CSCore
import UIKit

/// 画幅。决定采集格式——照片、预览与录像的宽高比随之变化。
enum CaptureAspect: String, CaseIterable, Sendable {
    case ratio4_3
    case ratio16_9

    var title: String {
        switch self {
        case .ratio4_3: "4:3"
        case .ratio16_9: "16:9"
        }
    }

    /// 给定宽高是否为本画幅（1% 容差：传感器格式未必是精确的 4:3）。
    func matches(width: Int32, height: Int32) -> Bool {
        guard width > 0, height > 0 else { return false }
        let ratio = Double(width) / Double(height)
        let target: Double = self == .ratio4_3 ? 4.0 / 3.0 : 16.0 / 9.0
        return abs(ratio - target) / target < 0.01
    }
}

/// 一段录好的视频。文件是临时目录里的明文 `.mov`，调用方入库后必须删除。
struct RecordedVideo: Sendable {
    let url: URL
    let duration: TimeInterval
}

enum CameraSessionError: LocalizedError {
    case notRunning
    case busy
    case recordingNotStarted
    case photoEncodingFailed

    var errorDescription: String? {
        switch self {
        case .notRunning: "相机尚未就绪"
        case .busy: "正在处理上一张，请稍候"
        case .recordingNotStarted: "录像尚未开始"
        case .photoEncodingFailed: "照片编码失败"
        }
    }
}

/// 在途拍照请求闸门。
///
/// AVCapturePhotoOutput.h 对 `capturePhotoWithSettings:delegate:` 的文档写明
/// "Clients need not wait for a capture photo request to complete before issuing
/// another request."——上一张没编完也允许提交下一张，连拍不必互相等。
/// 上限 3 是本 App 自己的资源护栏：系统内部对超出处理能力的请求自有排队
/// （captureReadiness 进入 NotReadyWaitingForProcessing），不设上限只会在
/// 极端连拍下堆内存。放在文件顶层而非 `CameraSession` 内：类型隔离不应
/// 继承 MainActor，模拟器单测才能直接驱动它。
struct InFlightPhotoGate {
    /// 同时在途上限。
    static let limit = 3

    private(set) var count = 0
    /// 任意一张在途时为真。
    var isCapturing: Bool { count > 0 }

    mutating func begin() throws {
        guard count < Self.limit else { throw CameraSessionError.busy }
        count += 1
    }

    mutating func end() {
        // 夹到 0：多余的 end 只说明有 bug，不该让计数变负把闸门永久卡死。
        count = max(0, count - 1)
    }
}

/// 相机采集会话。主 App 的拍照页与锁屏快拍扩展共用同一份实现。
///
/// 线程纪律（对照 Apple AVCam）：会话配置、`startRunning()`、设备参数调整全部在
/// `captureQueue` 上做——`startRunning()` 是阻塞调用，绝不能上主线程；界面可见的状态
/// （`@Published`）只在主线程更新。AVFoundation 的委托回调线程不定，统一回主线程再改状态。
@MainActor
final class CameraSession: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case configuring
        case running
        /// 没有可用摄像头（模拟器、设备被占用且无法恢复）。
        case unavailable
        case failed(String)
        /// 会话被系统临时抢占（来电、其他App占用摄像头/麦克风、多任务分屏、系统压力等），
        /// 会自动恢复，不等同于 `.failed`——UI 应提示"相机暂时不可用"而非永久错误态。
        case interrupted(String)
    }

    enum Authorization: Equatable {
        case notDetermined, granted, denied
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var authorization: Authorization = .notDetermined
    @Published private(set) var lens: CameraLens = .back
    @Published private(set) var flashMode: CameraFlashMode = .off
    @Published private(set) var torchOn = false
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var minZoom: CGFloat = CameraZoom.minimum
    @Published private(set) var maxZoom: CGFloat = CameraZoom.maximum
    @Published private(set) var isCapturingPhoto = false
    @Published private(set) var isRecording = false
    @Published private(set) var isRecordingPaused = false
    @Published private(set) var recordedSeconds = 0
    @Published private(set) var aspect: CaptureAspect = .ratio4_3
    /// 当前采集设备。预览层据此重建旋转协调器。
    @Published private(set) var currentDevice: AVCaptureDevice?
    /// 对焦是否还在调整（用来收起对焦框）。
    @Published private(set) var isAdjustingFocus = false

    nonisolated(unsafe) let session = AVCaptureSession()
    nonisolated let captureQueue = DispatchQueue(
        label: "com.nq9831.ConstructionSafetyCamera.capture",
        qos: .userInitiated
    )

    nonisolated(unsafe) private let photoOutput = AVCapturePhotoOutput()
    nonisolated(unsafe) private let videoOutput = AVCaptureVideoDataOutput()
    nonisolated(unsafe) private let audioOutput = AVCaptureAudioDataOutput()
    nonisolated(unsafe) private let recorder: AssetWriterRecorder

    /// 在途拍照委托。数组本身是主线程状态；委托的系统回调线程不定，
    /// 由委托自己把「完成」送回主线程摘除。
    private var inFlightPhotoDelegates: [PhotoCaptureDelegate] = []
    /// 在途闸门：最多 3 张同时在途（见类型注释里的头文件依据）。
    private var photoGate = InFlightPhotoGate()
    private var focusObservation: NSKeyValueObservation?
    private var durationTimer: Task<Void, Never>?
    /// AVCaptureSession 中断/恢复/运行时错误通知的观察者句柄，init 时注册、deinit 时移除。
    private var interruptionObserver: NSObjectProtocol?
    private var interruptionEndedObserver: NSObjectProtocol?
    private var runtimeErrorObserver: NSObjectProtocol?
    private var captureAngle: CGFloat = 90
    // 只在 captureQueue 上读写，主线程不碰。
    nonisolated(unsafe) private var outputsAdded = false
    nonisolated(unsafe) private var audioInputAdded = false
    private var position: AVCaptureDevice.Position = .back

    override init() {
        recorder = AssetWriterRecorder(queue: captureQueue)
        super.init()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(recorder, queue: captureQueue)
        audioOutput.setSampleBufferDelegate(recorder, queue: captureQueue)
        observeSessionNotifications()
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let interruptionEndedObserver { NotificationCenter.default.removeObserver(interruptionEndedObserver) }
        if let runtimeErrorObserver { NotificationCenter.default.removeObserver(runtimeErrorObserver) }
    }

    // MARK: - 生命周期

    /// 请求权限 → 配置 → 启动。幂等，可重复调用。
    func start() async {
        switch state {
        // `.interrupted`：会话仍已配置，系统会自行恢复（见 handleSessionInterruptionEnded），
        // 这里重新配置反而会打断恢复流程；恢复失败时那边会把状态落到 `.idle`，下次 start() 再重配。
        case .running, .configuring, .interrupted: return
        case .idle, .unavailable, .failed: break
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorization = .granted
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorization = granted ? .granted : .denied
        default:
            authorization = .denied
        }
        guard authorization == .granted else {
            state = .failed("未获得相机权限，请在系统设置里允许「施工相机·安全员」访问相机")
            return
        }

        state = .configuring
        let wantedPosition = position
        let wantedAspect = aspect
        let outcome: Result<AVCaptureDevice?, Error> = await withCheckedContinuation { continuation in
            captureQueue.async {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                self.addOutputsIfNeededLocked()
                let device = self.replaceVideoInputLocked(position: wantedPosition)
                self.session.commitConfiguration()
                guard let device else {
                    continuation.resume(returning: .success(nil))
                    return
                }
                self.session.startRunning()
                self.selectFormatAndFastCaptureLocked(aspect: wantedAspect, fourK: false)
                // 会话就绪即回到连续自动对焦/测光（AVCam 启动后的标准配置）：
                // 新挂上的设备默认停在单次对焦，不配置的话第一张往往没合焦就拍出去了。
                // 这里不能提前到 startRunning 之前——那时输入还没挂上，
                // fastCapturePrioritizationSupported 判不出真值；运行中修改该属性
                // 必须夹在 begin/commit 之间（头文件文档允许的第二个时机）。
                self.configureContinuousFocusAndExposureLocked(on: device)
                continuation.resume(returning: .success(device))
            }
        }

        switch outcome {
        case .success(let device):
            guard let device else {
                state = .unavailable
                return
            }
            finishDeviceChange(device)
            state = .running
            applyCaptureAngle(captureAngle)
        case .failure(let error):
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        durationTimer?.cancel()
        durationTimer = nil
        recorder.cancel()
        isRecording = false
        isRecordingPaused = false
        torchOn = false
        // 放弃在途照片：调用方不该为一个已被停掉的会话永远 await 下去，
        // 在途闸门也不能残留计数把下次拍摄卡死。委托若稍后才回调，
        // continuation 已被消费，finishPhoto 会在空列表上安全空跑。
        for delegate in inFlightPhotoDelegates {
            delegate.failIfPending(CameraSessionError.notRunning)
        }
        inFlightPhotoDelegates.removeAll()
        photoGate = InFlightPhotoGate()
        isCapturingPhoto = false
        captureQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
        state = .idle
    }

    // MARK: - 会话中断 / 恢复 / 运行时错误

    /// 注册 AVCaptureSession 的三个关键通知。只在 init 时调用一次——`session` 实例
    /// 随对象生命周期不变，无需在 start/stop 时重复注册。
    private func observeSessionNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionWasInterrupted,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let rawValue = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let reason = rawValue.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            Task { @MainActor [weak self] in
                self?.handleSessionInterrupted(reason: reason)
            }
        }
        interruptionEndedObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionInterruptionEnded,
            object: session,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSessionInterruptionEnded()
            }
        }
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
            Task { @MainActor [weak self] in
                self?.handleSessionRuntimeError(error)
            }
        }
    }

    /// 来电、FaceTime、其他App占用摄像头/麦克风、多任务分屏、系统压力等场景下，
    /// 系统会自动挂起会话；此前完全未监听这组通知，UI 会一直显示 `.running`，
    /// 用户对着实际已冻结的取景器操作，在途拍照请求也永不回调（见下方 capturePhoto 超时兜底）。
    private func handleSessionInterrupted(reason: AVCaptureSession.InterruptionReason?) {
        guard case .running = state else { return }
        let message = Self.describeInterruption(reason)
        state = .interrupted(message)
        failAllInFlightPhotos()
    }

    /// 中断结束：系统会在短暂延迟后自行恢复 `session.isRunning`，这里回读真实状态
    /// 而不是直接假定恢复成功。
    private func handleSessionInterruptionEnded() {
        guard case .interrupted = state else { return }
        captureQueue.async { [weak self] in
            guard let self else { return }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.state = running ? .running : .idle
            }
        }
    }

    /// 运行时错误：`mediaServicesWereReset` 按官方建议重新 `startRunning()`；
    /// 其余错误视为不可恢复，置为 `.failed` 由 UI 提示用户重新进入拍照页。
    private func handleSessionRuntimeError(_ error: AVError?) {
        failAllInFlightPhotos()
        guard error?.code == .mediaServicesWereReset else {
            state = .failed(error?.localizedDescription ?? "相机运行时错误")
            return
        }
        captureQueue.async { [weak self] in
            self?.session.startRunning()
        }
    }

    /// 与 `stop()` 中的清理逻辑保持一致：让所有在途拍照请求立即失败，重置闸门，
    /// 避免中断期间已提交但永不回调的请求把闸门永久占满。
    private func failAllInFlightPhotos() {
        for delegate in inFlightPhotoDelegates {
            delegate.failIfPending(CameraSessionError.notRunning)
        }
        inFlightPhotoDelegates.removeAll()
        photoGate = InFlightPhotoGate()
        isCapturingPhoto = false
    }

    private static func describeInterruption(_ reason: AVCaptureSession.InterruptionReason?) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: "App已进入后台，摄像头暂不可用"
        case .audioDeviceInUseByAnotherClient: "麦克风被其他App占用"
        case .videoDeviceInUseByAnotherClient: "摄像头被其他App占用"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "多任务分屏下摄像头不可用"
        case .videoDeviceNotAvailableDueToSystemPressure: "系统压力过高，摄像头暂停"
        default: "相机会话被系统中断"
        }
    }

    // MARK: - 镜头 / 闪光 / 手电 / 画幅

    func toggleLens() {
        guard !isRecording, case .running = state else { return }
        position = position == .back ? .front : .back
        let wantedPosition = position
        let wantedAspect = aspect
        captureQueue.async {
            self.session.beginConfiguration()
            let device = self.replaceVideoInputLocked(position: wantedPosition)
            self.session.commitConfiguration()
            guard let device else { return }
            self.selectFormatAndFastCaptureLocked(aspect: wantedAspect, fourK: false)
            // 换完镜头同样回到连续自动对焦/测光：新设备不会记得上一颗镜头的点按对焦。
            self.configureContinuousFocusAndExposureLocked(on: device)
            DispatchQueue.main.async {
                self.finishDeviceChange(device)
            }
        }
    }

    private func finishDeviceChange(_ device: AVCaptureDevice) {
        currentDevice = device
        lens = device.position == .back ? .back : .front
        if !lens.supportsFlash {
            flashMode = .off
        }
        torchOn = false
        minZoom = max(CameraZoom.minimum, device.minAvailableVideoZoomFactor)
        maxZoom = min(CameraZoom.maximum, device.maxAvailableVideoZoomFactor)
        zoom = min(max(device.videoZoomFactor, minZoom), maxZoom)
        applyCaptureAngle(captureAngle)
    }

    /// 徽章点按的候选倍数：1× / 2× / 4×，超出设备上限的去掉。
    var zoomStepTargets: [CGFloat] {
        [1, 2, 4].filter { CGFloat($0) <= maxZoom + 0.01 }
    }

    /// 设置变焦倍数（夹到 `minZoom…maxZoom`）。捏合时直接赋值，点徽章时平滑过渡。
    func setZoom(_ factor: CGFloat, animated: Bool = false) {
        let clamped = min(max(factor, minZoom), maxZoom)
        zoom = clamped
        guard let device = currentDevice else { return }
        captureQueue.async {
            do {
                try device.lockForConfiguration()
                if animated {
                    device.ramp(toVideoZoomFactor: clamped, withRate: 12)
                } else {
                    device.videoZoomFactor = clamped
                }
                device.unlockForConfiguration()
            } catch {
                // 配置锁拿不到时保持原倍数，下一次捏合会再试。
            }
        }
    }

    func setFlashMode(_ mode: CameraFlashMode) {
        guard lens.supportsFlash else { return }
        flashMode = mode
    }

    func cycleFlashMode() {
        setFlashMode(flashMode.next)
    }

    func setTorch(on: Bool) {
        guard let device = currentDevice, device.hasTorch else { return }
        torchOn = on
        captureQueue.async {
            do {
                try device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
            } catch {
                DispatchQueue.main.async { self.torchOn = false }
            }
        }
    }

    func setAspect(_ newAspect: CaptureAspect) {
        aspect = newAspect
        guard !isRecording else { return }
        captureQueue.async {
            self.selectFormatAndFastCaptureLocked(aspect: newAspect, fourK: false)
        }
    }

    // MARK: - 对焦 / 测光

    /// 在指定设备坐标处对焦并测光。坐标必须已经过预览层换算。
    func focusAndExpose(atDevicePoint point: CGPoint) {
        guard let device = currentDevice else { return }
        isAdjustingFocus = true
        captureQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
                if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                if device.isExposureModeSupported(.autoExpose) { device.exposureMode = .autoExpose }
                // 手动指定焦点期间关闭「主体变化监测」，否则对焦点会自己跑掉。
                device.isSubjectAreaChangeMonitoringEnabled = false
                device.unlockForConfiguration()
            } catch {
                DispatchQueue.main.async { self.isAdjustingFocus = false }
            }
        }
        // AVCam 的做法：单次对焦结束后（isAdjustingFocus 变回 false），只要对焦模式
        // 不是手动锁定（.locked），就切回连续自动对焦/测光，让镜头恢复追焦——
        // 设备停在 .autoFocus 的话，画面再变也不会重新合焦，下一张就是糊的。
        // 对焦点保持在用户点按处，不回中心：回中心会让刚点下的对焦框自己跳走。
        focusObservation = device.observe(\.isAdjustingFocus, options: [.new]) { device, change in
            guard change.newValue == false else { return }
            do {
                try device.lockForConfiguration()
                // 「对焦中关闭主体监测、结束后恢复」：监测恢复后，主体再变时系统自动补对焦。
                device.isSubjectAreaChangeMonitoringEnabled = true
                if device.focusMode != .locked {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.unlockForConfiguration()
            } catch {}
            // 观察只用于检测本次点按对焦的完成，收尾后撤掉，免得连续对焦的
            // 后续抖动反复触发恢复逻辑。异步跳主线程：不要在 KVO 回调栈里销毁观察者。
            DispatchQueue.main.async { [weak self] in
                self?.focusObservation = nil
                self?.isAdjustingFocus = false
            }
        }
    }

    /// 恢复为连续自动对焦 / 测光，焦点回屏幕中心。
    func resetFocusIfFocused() {
        focusObservation = nil
        isAdjustingFocus = false
        guard let device = currentDevice else { return }
        captureQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                let center = CGPoint(x: 0.5, y: 0.5)
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = center }
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = center }
                device.isSubjectAreaChangeMonitoringEnabled = true
                device.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - 拍照

    /// 拍照并返回已按设备朝向摆正的 JPEG 字节。
    ///
    /// 两个系统行为**刻意不碰**（依据均为 AVCapturePhotoOutput.h 的文档原文）：
    /// - 零快门延迟：`zeroShutterLagEnabled` 文档写明 "For apps linked on or after
    ///   iOS 17 zero shutter lag is automatically enabled when supported"——本 App
    ///   部署目标 iOS 17，链接新 SDK 后系统已自动开启；该属性变更需要 lengthy
    ///   reconfiguration，手动再设一次只会多一次渲染管线重建。
    /// - 延迟出高质量图（`autoDeferredPhotoDeliveryEnabled`）：取证照片必须当场
    ///   拿到字节入库建链，不适用「先交快图、事后补高质量图」的交付方式，保持默认关闭。
    ///
    /// 并发在途：`capturePhotoWithSettings:delegate:` 的文档写明 "Clients need not
    /// wait for a capture photo request to complete before issuing another request."
    /// ——允许上一张没完成就提交下一张，因此用 `InFlightPhotoGate` 支持最多 3 张
    /// 同时在途。本方法在主线程只做设置组装（纯内存操作），随即把拍摄请求派发到
    /// `captureQueue` 提交，主线程零耗时操作。
    func capturePhoto() async throws -> Data {
        guard case .running = state else { throw CameraSessionError.notRunning }
        guard !isRecording else { throw CameraSessionError.busy }
        // 3 张在途以内直接放行（头文件允许并发提交），满额才拒绝。
        try photoGate.begin()
        isCapturingPhoto = photoGate.isCapturing

        // 闪光灯：前置镜头没有，只有在设备支持该档位时才写进设置。
        let wantedFlash: AVCaptureDevice.FlashMode?
        if lens.supportsFlash {
            wantedFlash = switch flashMode {
            case .off: .off
            case .auto: .auto
            case .on: .on
            }
        } else {
            wantedFlash = nil
        }
        let settings = Self.makePhotoSettings(
            availableCodecTypes: photoOutput.availablePhotoCodecTypes,
            supportedFlashModes: photoOutput.supportedFlashModes,
            wantedFlashMode: wantedFlash,
            maxPhotoQualityPrioritization: photoOutput.maxPhotoQualityPrioritization
        )

        let wantedAngle = captureAngle
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = PhotoCaptureDelegate(continuation: continuation) { [weak self] id in
                self?.finishPhoto(id: id)
            }
            inFlightPhotoDelegates.append(delegate)
            captureQueue.async {
                if let connection = self.photoOutput.connection(with: .video),
                   connection.isVideoRotationAngleSupported(wantedAngle) {
                    connection.videoRotationAngle = wantedAngle
                }
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
            // 超时兜底：若中断/硬件异常发生在请求提交之后、系统回调之前（见
            // `handleSessionInterrupted` 的注释），`didFinishProcessingPhoto` 可能永不
            // 触发，continuation 永不 resume，调用方会无限期挂起、在途闸门被永久占满。
            // 8 秒远超正常拍照耗时，超时后主动判失败并释放闸门；`failIfPending`/
            // `finishPhoto` 均已做幂等保护，和真实回调竞态也不会重复扣减。
            Task { [weak self, weak delegate] in
                try? await Task.sleep(for: .seconds(8))
                guard let delegate else { return }
                delegate.failIfPending(CameraSessionError.photoEncodingFailed)
                self?.finishPhoto(id: delegate.id)
            }
        }
    }

    /// 组装单次拍摄设置。纯函数、不依赖会话（模拟器上可直测）。
    ///
    /// 画质优先级直接取输出的上限：头文件校验规则写明 "The photoQualityPrioritization
    /// you specify may not be a greater number than the photo output's
    /// maxPhotoQualityPrioritization"，而会话配置里上限已拉到 `.quality`（取证照片
    /// 要用满画质，`.quality` 还会按文档开启光学防抖），所以这里赋上限值永远不会越界，
    /// 也杜绝了被旧逻辑偷偷降到 `.balanced` 的可能。
    /// 闪光档位不在输出支持列表里就不写入（写入了会抛 NSInvalidArgumentException）。
    nonisolated static func makePhotoSettings(
        availableCodecTypes: [AVVideoCodecType],
        supportedFlashModes: [AVCaptureDevice.FlashMode],
        wantedFlashMode: AVCaptureDevice.FlashMode?,
        maxPhotoQualityPrioritization: AVCapturePhotoOutput.QualityPrioritization
    ) -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        if availableCodecTypes.contains(.jpeg) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            settings = AVCapturePhotoSettings()
        }
        if let wanted = wantedFlashMode, supportedFlashModes.contains(wanted) {
            settings.flashMode = wanted
        }
        settings.photoQualityPrioritization = maxPhotoQualityPrioritization
        return settings
    }

    /// 拍照委托完成：摘除在途项、同步「拍摄中」标志。只从主线程调用（见委托的 onFinish）。
    private func finishPhoto(id: UUID) {
        inFlightPhotoDelegates.removeAll { $0.id == id }
        photoGate.end()
        isCapturingPhoto = photoGate.isCapturing
    }

    /// 等在途照片全部完成（`isCapturingPhoto` 在主线程更新，所以轮询它即可）。
    /// 最多等 2 秒：照片处理卡死时不让录像永远起不来，超时由调用方按 busy 处理。
    private func waitForInFlightPhotos() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while isCapturingPhoto, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - 录像

    func startRecording(fourK: Bool, muted: Bool) async throws {
        guard case .running = state else { throw CameraSessionError.notRunning }
        guard !isRecording else { throw CameraSessionError.busy }
        // 长按快门转录像时，按下那一刻拍的照片通常还在处理：等照片输出空闲再改会话
        // 配置（加麦克风、换录像格式），而不是直接报「正在处理」让录像起不来。
        await waitForInFlightPhotos()
        guard !isCapturingPhoto else { throw CameraSessionError.busy }

        // 麦克风权限推迟到这里才要：不录像的人不该一打开相机就被问「能否录音」。
        var recordWithoutSound = muted
        if !recordWithoutSound {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                break
            case .notDetermined:
                recordWithoutSound = !(await AVCaptureDevice.requestAccess(for: .audio))
            default:
                recordWithoutSound = true
            }
        }

        let wantedAspect = aspect
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            captureQueue.async {
                self.session.beginConfiguration()
                if !recordWithoutSound {
                    self.addAudioInputLocked()
                }
                self.selectFormatLocked(aspect: wantedAspect, fourK: fourK)
                // 还在 begin/commit 之间：正是头文件允许设置 fast capture 的时机之一。
                self.enableFastCapturePrioritizationLocked()
                self.session.commitConfiguration()
                continuation.resume()
            }
        }
        if !recordWithoutSound, !audioInputAdded {
            recordWithoutSound = true
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("record-\(UUID().uuidString).mov")
        recorder.start(url: url, muted: recordWithoutSound)
        isRecording = true
        isRecordingPaused = false
        recordedSeconds = 0
        startDurationTimer()
    }

    func pauseRecording() {
        guard isRecording else { return }
        recorder.pause()
        isRecordingPaused = true
    }

    func resumeRecording() {
        guard isRecording else { return }
        recorder.resume()
        isRecordingPaused = false
    }

    /// 停止并返回录像文件。时长不足 0.5 秒会抛错并删除文件。
    func stopRecording() async throws -> RecordedVideo {
        guard isRecording else { throw CameraSessionError.recordingNotStarted }
        durationTimer?.cancel()
        durationTimer = nil
        defer {
            isRecording = false
            isRecordingPaused = false
            // 录完恢复拍照画幅（4K 录制可能把格式切成了 16:9）。
            let wantedAspect = aspect
            captureQueue.async {
                self.selectFormatAndFastCaptureLocked(aspect: wantedAspect, fourK: false)
            }
        }
        let output = try await recorder.stop()
        recordedSeconds = Int(output.duration.rounded())
        return RecordedVideo(url: output.url, duration: output.duration)
    }

    /// 丢弃当前录像并删除临时文件，不抛错。
    func cancelRecording() {
        guard isRecording else { return }
        durationTimer?.cancel()
        durationTimer = nil
        recorder.cancel()
        isRecording = false
        isRecordingPaused = false
        recordedSeconds = 0
        let wantedAspect = aspect
        captureQueue.async {
            self.selectFormatAndFastCaptureLocked(aspect: wantedAspect, fourK: false)
        }
    }

    private func startDurationTimer() {
        durationTimer = Task { [weak self] in
            while let self, !Task.isCancelled, self.isRecording {
                let duration: TimeInterval = await withCheckedContinuation { continuation in
                    self.captureQueue.async {
                        continuation.resume(returning: self.recorder.recordedDuration)
                    }
                }
                self.recordedSeconds = Int(duration.rounded(.down))
                try? await Task.sleep(for: .seconds(0.5))
            }
        }
    }

    // MARK: - 旋转

    /// 预览层报告的拍摄角度变化：写进照片与视频输出连接，成片才是「拿正」的。
    func applyCaptureAngle(_ angle: CGFloat) {
        captureAngle = angle
        captureQueue.async {
            for connection in [self.photoOutput.connection(with: .video), self.videoOutput.connection(with: .video)] {
                guard let connection, connection.isVideoRotationAngleSupported(angle) else { continue }
                // 前置镜头的成片不镜像：镜子里的样子留给预览，证据照片要和实物一致。
                if connection.automaticallyAdjustsVideoMirroring {
                    connection.automaticallyAdjustsVideoMirroring = false
                }
                connection.videoRotationAngle = angle
            }
        }
    }

    // MARK: - 会话配置（以下方法只在 captureQueue 上调用）

    nonisolated private func addOutputsIfNeededLocked() {
        guard !outputsAdded else { return }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        photoOutput.isLivePhotoCaptureEnabled = false
        // 上限拉到 .quality：单张拍摄设置不得超过该上限（头文件校验规则），
        // 且文档写明设为 .quality 会开启光学防抖——取证照片要用满画质。
        photoOutput.maxPhotoQualityPrioritization = .quality
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }
        outputsAdded = true
    }

    /// 选画幅，并重新确认快速拍摄优先级（见 `enableFastCapturePrioritizationLocked`）。
    nonisolated private func selectFormatAndFastCaptureLocked(aspect: CaptureAspect, fourK: Bool) {
        selectFormatLocked(aspect: aspect, fourK: fourK)
        session.beginConfiguration()
        enableFastCapturePrioritizationLocked()
        session.commitConfiguration()
    }

    /// 按需打开快速拍摄优先级。只在 begin/commit 之间或 startRunning 之前调用——
    /// 头文件文档对 `isFastCapturePrioritizationEnabled` 的时机要求
    /// （"you should set this property to YES before calling startRunning or within
    /// beginConfiguration and commitConfiguration while running"）。
    ///
    /// 为什么要反复确认：文档写明换镜头/换格式后 `fastCapturePrioritizationSupported`
    /// 可能变化，"When this property changes from YES to NO,
    /// fastCapturePrioritizationEnabled also reverts to NO ... you may need to set
    /// fastCapturePrioritizationEnabled = YES again"。本 App 连拍时要靠系统自动
    /// 降级来跟上拍摄节奏，所以每次选完格式都重新打开一次。
    nonisolated private func enableFastCapturePrioritizationLocked() {
        guard photoOutput.isFastCapturePrioritizationSupported,
              !photoOutput.isFastCapturePrioritizationEnabled else { return }
        photoOutput.isFastCapturePrioritizationEnabled = true
    }

    /// 设备回到「连续自动对焦 + 连续自动测光 + 主体变化监测」的默认工作模式，
    /// 对焦点/测光点回屏幕中心。设备默认停在单次对焦上，会话启动或换镜头后
    /// 不主动配置，第一张照片往往还没合焦就拍出去了。只在 captureQueue 上调用。
    nonisolated private func configureContinuousFocusAndExposureLocked(on device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            let center = CGPoint(x: 0.5, y: 0.5)
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = center }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = center }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        } catch {
            // 拿不到配置锁就跳过：下一次 start/切镜头/画幅切换还会再配。
        }
    }

    /// 把视频输入换成指定位置的镜头。返回新设备；找不到可用摄像头时返回 nil。
    nonisolated private func replaceVideoInputLocked(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        for input in session.inputs where (input as? AVCaptureDeviceInput)?.device.hasMediaType(.video) == true {
            session.removeInput(input)
        }
        guard let device = Self.findCamera(for: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return nil
        }
        session.addInput(input)
        return device
    }

    nonisolated private func addAudioInputLocked() {
        guard !audioInputAdded,
              let microphone = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: microphone),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)
        audioInputAdded = true
    }

    /// 选一个宽高比匹配、面积最大的格式；要求 4K 时优先 3840×2160。
    nonisolated private func selectFormatLocked(aspect: CaptureAspect, fourK: Bool) {
        guard let device = (session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first(where: { $0.hasMediaType(.video) })) else { return }
        guard let format = Self.bestFormat(in: device.formats, aspect: aspect, fourK: fourK),
              format != device.activeFormat else { return }
        do {
            try device.lockForConfiguration()
            let zoomFactor = device.videoZoomFactor
            device.activeFormat = format
            // 换格式会改变可用变焦范围，按新范围重新夹取。
            device.videoZoomFactor = min(
                max(zoomFactor, device.minAvailableVideoZoomFactor),
                device.maxAvailableVideoZoomFactor
            )
            device.unlockForConfiguration()
        } catch {
            // 换不了格式就保持当前格式：宁可画幅不对，也不能让取景中断。
        }
    }

    nonisolated static func bestFormat(
        in formats: [AVCaptureDevice.Format],
        aspect: CaptureAspect,
        fourK: Bool
    ) -> AVCaptureDevice.Format? {
        let matching = formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return aspect.matches(width: dimensions.width, height: dimensions.height)
        }
        if fourK, let ultraHD = matching.first(where: { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dimensions.width == 3840 && dimensions.height == 2160
        }) {
            return ultraHD
        }
        return matching.max { lhs, rhs in
            let lhsSize = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let rhsSize = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            return Int64(lhsSize.width) * Int64(lhsSize.height) < Int64(rhsSize.width) * Int64(rhsSize.height)
        }
    }

    /// 按优先级找摄像头：后置优先多摄虚拟设备，变焦切换镜头时画面才不会跳。
    nonisolated static func findCamera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let deviceTypes: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: deviceTypes, mediaType: .video, position: position)
        for type in deviceTypes {
            if let device = discovery.devices.first(where: { $0.deviceType == type }) {
                return device
            }
        }
        return nil
    }
}

/// 单次拍照的委托：把系统回调桥接成一次 `await`，并把 id 送回主线程摘除在途项。
///
/// 线程约定（显式 `@unchecked Sendable` 把它写成契约）：AVFoundation 的回调线程不定，
/// `continuation` 的 resume 线程安全，直接在回调线程消费（置 nil 保证只 resume 一次）；
/// 在途列表与 `isCapturingPhoto` 是主线程状态，经 `Task { @MainActor }` 回主线程更新。
/// `continuation` 的读写同时可能来自回调线程与会话停止（`failIfPending`），用锁保护。
private final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    /// 会话据此从在途列表里摘除本委托。
    let id = UUID()
    private let onFinish: @MainActor @Sendable (UUID) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(
        continuation: CheckedContinuation<Data, Error>,
        onFinish: @escaping @MainActor @Sendable (UUID) -> Void
    ) {
        self.continuation = continuation
        self.onFinish = onFinish
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard let continuation = takeContinuation() else { return }
        if let error {
            continuation.resume(throwing: error)
        } else if let data = photo.fileDataRepresentation() {
            continuation.resume(returning: data)
        } else {
            continuation.resume(throwing: CameraSessionError.photoEncodingFailed)
        }
        let id = self.id
        Task { @MainActor in onFinish(id) }
    }

    /// 会话停止时放弃等待：调用方不该为一个已被停掉的会话永远 await 下去。
    /// 系统若稍后才回调，continuation 已被消费，回调路径安全空跑。
    func failIfPending(_ error: Error) {
        takeContinuation()?.resume(throwing: error)
    }

    /// 取走（并清空）continuation，保证 resume 恰好一次。
    private func takeContinuation() -> CheckedContinuation<Data, Error>? {
        lock.withLock {
            let pending = continuation
            continuation = nil
            return pending
        }
    }
}
