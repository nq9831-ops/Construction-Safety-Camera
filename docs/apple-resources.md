# Apple 官方资源索引

> 建立于 2026-12-14。抓取方式：`curl` 直连 `developer.apple.com`（`web_fetch` 走代理通道不通，直连可用）。
> 本地留存的原始数据在 `docs/apple/`：
> - `samplecode-index.json` — 官方示例代码全量索引（460 KB，含标题与摘要）
> - `locked-camera-capture-guide.json` — 锁屏相机扩展指南正文
> - `locked-camera-capture-api.json` — LockedCameraCapture API 清单
>
> 本文只列**与本项目相关**的条目，不追求穷举。

## 一、开发规范（硬约束，来自官方文档原文）

这些不是建议，是 Apple 明确写下的系统行为。违反会导致功能失效或扩展被终止。

| 约束 | 来源 | 我们的现状 |
| --- | --- | --- |
| 锁屏相机扩展必须有活跃相机会话**且使用 `AVCaptureEventInteraction`** 处理硬件按钮，否则**启动后立即被系统终止** | `locked-camera-capture-guide.json` | ✅ 已挂（`Extension/SecureCaptureExtension.swift`） |
| 扩展**不能访问网络** | 同上 | ✅ 本来就不联网 |
| 扩展**不能读写 App Group 共享容器** | 同上 | ✅ 只用 `sessionContentURL` |
| 扩展被挂起时，系统会**清空其容器目录** | 同上 | ✅ 已用 `sessionContentUpdates` 实时搬走产物 |
| 相机权限继承自主 App；未授权时系统会提示解锁并跳回 App | 同上 | ✅ 与现有权限流程一致 |
| `LockedCameraCapture` 需 **iOS 18.0+**（部分 API 18.1） | SDK swiftinterface | ✅ 扩展单独设 18.0 |

**入口的正解**（此前我判断错、已更正）：

> A locked camera capture extension allows people to access your app's camera experience quickly from **a WidgetKit control in Control Center, from the Lock Screen, or with the Action button**.

即：**Action Button 可用**，但要先提供 **Control Widget + `CameraCaptureIntent`**，由用户把 control 挂到控制中心 / 锁屏 / Action Button。`CameraCaptureIntent` 必须同时编入 app target、control widget target、capture extension target 三处。

## 二、官方示例代码（筛出与我们直接相关的）

Apple 示例代码页面本身是 SPA，`/tutorials/data/.../samplecode/<slug>.json` 不返回数据源（返回 HTML 外壳），因此**未下载 zip**。下列条目通过索引 JSON 核实存在，附摘要。

| 示例 | 与本项目的关系 | 链接 |
| --- | --- | --- |
| **Building a responsive camera app that launches quickly** | 直接对应 PRD「冷启动到取景器 ≤1.5s」：延后配置采集输出、推迟非关键 UI | `/documentation/samplecode/building-a-responsive-camera-app-that-launches-quickly` |
| **Adopting SwiftData for a Core Data app** | 对应我们的 11 个 SwiftData 实体与迁移策略 | `/documentation/samplecode/adopting-swiftdata-for-a-core-data-app` |
| **Adopting live updates in Core Location** | 对应 `LocationProvider`：用 async 事件简化定位投递 | `/documentation/samplecode/adopting-live-updates-in-core-location` |
| **Monitoring location changes with Core Location** | 同上，含边界与更新策略 | `/documentation/samplecode/monitoring-location-changes-with-core-location` |
| **Finding the sharpest image in a sequence of captured images** | 对应「全景+特写」「连拍」时挑最清晰一张 | `/documentation/samplecode/finding-the-sharpest-image-in-a-sequence-of-captured-images` |
| **AVMultiCamPiP: Capturing from Multiple Cameras** | 多机位，MVP 不需要，留给后续扩展 | `/documentation/samplecode/avmulticampip-capturing-from-multiple-cameras` |
| **Fruta: Building a feature-rich app with SwiftUI** | Widget / App Clip 结构参考，将来做 Control Widget 时看它的 target 组织方式 | `/documentation/samplecode/fruta-building-a-feature-rich-app-with-swiftui` |

完整索引见 `docs/apple/samplecode-index.json`。

## 三、设计资源

| 资源 | 地址 | 是否落地 |
| --- | --- | --- |
| 设计模板（Sketch / Photoshop / Icon） | `developer.apple.com/cn/design/resources/` | **未下载**。均为 `.dmg` 大包，用于图标与界面稿制作；我们不做图标设计，界面用 SF Symbols + 系统组件，故不引入 |
| iOS 27 Icon Templates | `devimages-cdn.apple.com/design/resources/download/iOS-27-Icon-Templates-Photoshop-Illustrator.dmg` | 同上下载链接备查，未落地 |
| 字体 | `developer.apple.com/fonts/` | 使用**系统字体**（SF Pro），代码里用 `.system(size:weight:)`，无需捆绑字体文件 |
| 徽章与商标 | `developer.apple.com/licensing-trademarks/` | App Store 徽章有使用条款，**上架前**再依条款取用，当前不需要 |

## 四、对我们的具体约束（落到代码层的约定）

1. **相机**：不用 `UIImagePickerController`（PRD §3.2）；自定义 `AVCaptureSession`；启动性能参考上面的 responsive camera 示例
2. **定位**：`CLLocationManager` 委托 + async 包装，失败不阻塞拍摄（PRD §6.4）
3. **持久化**：只用 SwiftData，Schema 集中在 `ModelContainerFactory`
4. **扩展**：遵循本文第一节全部硬约束
5. **界面**：系统组件 + SF Symbols + 语义色；不自造手势、不捆绑字体
6. **新增第三方依赖前必须先论证**（当前零依赖）

## 五、待办

| 项 | 说明 |
| --- | --- |
| Control Widget + `CameraCaptureIntent` | ✅ 已实现：`ControlWidget/CaptureControl.swift` + `Shared/CaptureIntent.swift`，按官方要求编入三处（主 App / CaptureControl / SecureCapture）；模拟器构建通过，`PlugIns/CaptureControl.appex` 已嵌入主 App。**未验证**：真机「设置 → 相机 → 相机控制」里是否出现本 App（需真机确认） |
| 下载官方示例 zip | 需另找正确下载路径；当前只建了索引 |
