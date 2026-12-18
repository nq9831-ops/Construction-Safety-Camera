import AVFoundation
import AVKit
import SwiftUI

/// 取景器：`layerClass` 直接设为 `AVCaptureVideoPreviewLayer` 的 UIView 容器。
///
/// 三件事都收在这里，因为只有它同时拿得到图层、窗口和当前设备：
/// 1. **旋转**（对照 Apple《Supporting device rotation in your camera app》）：每个设备配一个
///    `AVCaptureDevice.RotationCoordinator`，在视图进窗口之后再建；预览角度写给预览层连接，
///    拍摄角度回传给会话写进照片 / 视频输出连接。换镜头（设备变了）就重建并重新绑定。
/// 2. **点按对焦**：坐标用 `captureDevicePointConverted(fromLayerPoint:)` 换算——官方换算会考虑
///    `resizeAspect` 的黑边，手算坐标系在非 4:3 屏上必然偏。
/// 3. **系统交互挂载**：`AVCaptureEventInteraction` 是 iOS 17.2+ 的类型，不能出现在部署目标
///    17.0 的存储属性上，所以用闭包让调用方在视图创建后自己 `addInteraction`。
struct CameraPreview: UIViewRepresentable {
    @ObservedObject var camera: CameraSession

    /// 取景视图创建后调用一次，用来挂系统交互（如硬件相机键的 `AVCaptureEventInteraction`）。
    var attachInteractions: ((UIView) -> Void)? = nil
    /// 单指点按：`layerPoint` 是预览层坐标（用来画对焦框），`devicePoint` 是换算后的设备坐标。
    var onTap: ((_ layerPoint: CGPoint, _ devicePoint: CGPoint) -> Void)? = nil
    /// 协调器给出的「拍摄角度」变化时回调。
    var onCaptureAngleChange: ((CGFloat) -> Void)? = nil

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.previewLayer.session = camera.session
        // 完整显示成片画幅（不足处留黑边）：取景器里看到的范围 = 成片的范围。
        // 铺满裁切（`resizeAspectFill`）时成片的边缘在屏幕之外，贴边的水印预览就对不上成片。
        view.previewLayer.videoGravity = .resizeAspect
        view.onTap = onTap
        view.onCaptureAngleChange = onCaptureAngleChange
        view.bind(device: camera.currentDevice)
        attachInteractions?(view)
        return view
    }

    func updateUIView(_ view: CameraPreviewView, context: Context) {
        view.onTap = onTap
        view.onCaptureAngleChange = onCaptureAngleChange
        view.bind(device: camera.currentDevice)
    }
}

/// 承载预览图层的视图。
final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    var onTap: ((_ layerPoint: CGPoint, _ devicePoint: CGPoint) -> Void)?
    var onCaptureAngleChange: ((CGFloat) -> Void)?

    private var desiredDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewAngleObservation: NSKeyValueObservation?
    private var captureAngleObservation: NSKeyValueObservation?
    private lazy var tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .black
        tapRecognizer.cancelsTouchesInView = false
        addGestureRecognizer(tapRecognizer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAccessibilityElement = false
        backgroundColor = .black
        tapRecognizer.cancelsTouchesInView = false
        addGestureRecognizer(tapRecognizer)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        rebuildCoordinatorIfNeeded()
    }

    /// 告知当前采集设备。设备变了（切换前后置）就重建旋转协调器。
    func bind(device: AVCaptureDevice?) {
        guard desiredDevice !== device else { return }
        desiredDevice = device
        rebuildCoordinatorIfNeeded()
    }

    // MARK: - 旋转协调

    private func rebuildCoordinatorIfNeeded() {
        // 协调器靠窗口判断界面朝向，进窗口之前建没有意义。
        guard window != nil, let device = desiredDevice else { return }
        guard rotationCoordinator?.device !== device else { return }

        previewAngleObservation = nil
        captureAngleObservation = nil
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator

        // 先同步一次当前角度，避免首帧方向不对。
        if let connection = previewLayer.connection {
            connection.videoRotationAngle = coordinator.videoRotationAngleForHorizonLevelPreview
        }
        let captureAngle = coordinator.videoRotationAngleForHorizonLevelCapture
        DispatchQueue.main.async { [weak self] in
            self?.onCaptureAngleChange?(captureAngle)
        }

        // KVO 回调线程不确定；图层与界面状态只能在主线程动。
        previewAngleObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.new]
        ) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                if let connection = self.previewLayer.connection {
                    connection.videoRotationAngle = angle
                }
            }
        }
        captureAngleObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelCapture,
            options: [.new]
        ) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async {
                self?.onCaptureAngleChange?(angle)
            }
        }
    }

    // MARK: - 点按对焦

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard desiredDevice != nil else { return }
        let layerPoint = recognizer.location(in: self)
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        onTap?(layerPoint, devicePoint)
    }
}
