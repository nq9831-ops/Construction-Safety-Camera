import AppIntents

/// 锁屏 / 控制中心 / 操作按钮上的「拍照取证」入口。
///
/// `CameraCaptureIntent` 告诉系统：这个意图会启动一个使用相机的拍摄扩展。
/// 它必须**同时编进主 App、拍摄扩展、控件三个 target**——少任何一处，系统都不会
/// 把本 App 列进「设置 › 相机 › 相机控制」，控件也只会打开主 App 而不进扩展。
///
/// 不声明 `AppContext`（默认 `Never`）：扩展不需要从主 App 带任何启动参数。
@available(iOS 18.0, *)
struct CaptureIntent: AppIntent, CameraCaptureIntent {
    static let title: LocalizedStringResource = "拍照取证"
    static let description = IntentDescription("在锁屏或控制中心直接启动施工取证相机")
    /// 拍完要回到主 App 加密入库。
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        .result()
    }
}
