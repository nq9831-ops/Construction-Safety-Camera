import AppIntents
import SwiftUI
import WidgetKit

/// 控制中心 / 锁屏 / 操作按钮上的「拍照取证」控件。
///
/// 按钮的动作必须是 `CaptureIntent`（一个 `CameraCaptureIntent`）：系统据此启动
/// 拍摄扩展，而不是只把主 App 打开。`kind` 是控件的稳定标识，用户添加后靠它认回。
@available(iOS 18.0, *)
@main
struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nq9831.ConstructionSafetyCamera.capture") {
            ControlWidgetButton(action: CaptureIntent()) {
                Label("拍照取证", systemImage: "camera.viewfinder")
            }
        }
        .displayName("安全取证")
        .description("锁屏或控制中心直接拍下施工取证照片")
    }
}
