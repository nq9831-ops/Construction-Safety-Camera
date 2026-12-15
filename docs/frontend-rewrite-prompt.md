# Construction Safety Camera — SwiftUI 前端重写总提示词（全功能版）

> 交给接手模型的总任务书。可视化设计稿：`docs/design-proposal-v2.html`（浏览器打开，七屏+科技风+修复层全在）。其他文档：`docs/prd.md`、`architecture.md`、`ui-design.md`、`roadmap.md`（部分过时，以本提示词与代码为准）。

## 0 任务

为 iOS 施工安全取证相机 **Construction Safety Camera** 从零重写整个前端。上一轮已把全部旧前端（App/）、扩展（Extension/ControlWidget/Shared）、UI 测试（UITests）**删除并从 git 历史抹除**——现在仓库里没有任何前端代码。按 `docs/design-proposal-v2.html` 七屏 + 本提示词的全功能清单实现，真机验收。

## 1 仓库现状与起点

- 仓库：`/Users/hc/Documents/Construction-Safety-Camera Public`；远端 GitHub `nq9831-ops/Construction-Safety-Camera`（push 直连 github，fetch 走 ghproxy 前缀）。
- **`Sources/CSCore` 逻辑层完整存在，244 个 swift test 全绿——直接复用，别重写**。文件：`Crypto/`（AES-GCM、Keychain 主密钥、FileStore）、`Export/`（PDF 报告、ZipWriter）、`Models/`（AuditLog/Capture/Category/FileAsset/Photo/Project/Site/Tag/Template/UserProfile/WatermarkRule）、`Storage/ModelContainerFactory`、`Team/TeamModels`、`TimeSync`、`Watermark/`（CaptureFieldBuilder/QRCodeRenderer/WatermarkField/WatermarkFieldCatalog/WatermarkLayout/WatermarkPreviewMetrics/WatermarkRebaker/WatermarkRenderer/WatermarkStyle/WatermarkTemplate）。`ls Sources/CSCore` 可看全。
- **`project.yml`**：主 target `ConstructionSafetyCamera` 的 `sources: []`（重建 `App/` 后填 `- path: App`）；Info 键（各权限文案/显示名/`UISupportedInterfaceOrientations` 含横屏/ITSAppUsesNonExemptEncryption:NO）都在主 target 配置里，别丢。扩展 target 块（SecureCapture/CaptureControl/AppUITests）已删，需重建（见 §5.16）。
- 构建链：`xcodegen generate`（已装 `xcodegen`）→ `xcodebuild`。真机 `00008150-001E15A40133C01C`（iPhone 17 Pro），装/启：`xcrun devicectl device install app --device … <app>` + `process launch --device … com.nq9831.ConstructionSafetyCamera`。**模拟器没有摄像头，相机相关一律真机验**。
- 真机截图通道：写 XCUITest（`XCUIScreen.main.screenshot()` → XCTAttachment，`.keepAlways`）→ `xcodebuild test -only-testing:AppUITests/… -resultBundlePath X.xcresult` → `xcrun xcresulttool export attachments --path X.xcresult --output-path Y` → 读 PNG。

## 2 硬约束（用户长期指令，逐条不可违反）

1. **严格遵守 iOS 开发规范/HIG**；优先 Apple 官方示例与官方 API（AVCam / Supporting device rotation in your camera app / LockedCameraCapture 文档）。
2. **不重复造轮子**：LazyVGrid、`.scrollTargetBehavior(.paging)`、`.scrollPosition(id:)`、`MagnifyGesture`、`AVCaptureDevice.RotationCoordinator`、`UIWindowScene.requestGeometryUpdate`、`.safeAreaInset`、`.ultraThinMaterial` 等系统能力直接上；不引第三方库。
3. **绝不出现相册选择器/外部导图入口**：所有影像只来自现场相机采集与锁屏快拍扩展（无 PhotosPicker、无导入）。
4. **小屏兼容**：iPhone SE / 13 mini（375pt 宽）必须可用，不能溢出/遮挡。
5. **真机调试**（模拟器无相机）。**不改签名配置**（沿用 project.yml 现有 DEVELOPMENT_TEAM 等）。
6. **LockedCameraCapture 三件套必须齐**：CameraCaptureIntent 必须同时存在于三个 target（主 App、拍摄扩展、Widget 控件）；控件里把它作为 Control 的 App Intent 传入（否则按钮只开主 App 不进扩展）；见 §5.16。
7. 纯本地存储 + AES-GCM 加密（FileProtection、备份排除已在 CSCore）；**开屏广告只留接口**（SplashAdProviding，provider=nil 时零开销直通）。
8. 图库查看体验**对齐 iPhone 自带图库**（手势规格见 §5.5）。

## 3 设计语言（`docs/design-proposal-v2.html` 的 CSS :root 精确值）

- 色板：背景 `#000`、面板 `#1C1C1E`、次级面板 `#2C2C2E`、分隔 `rgba(84,84,88,.6)`、文字 `#fff`/次级 `rgba(235,235,245,.6)`、accent `#0A84FF`、success `#30D158`、danger `#FF453A`、**品牌橙 `#FF6B00`**（栏目选中/主强调）、yellow `#FFD60A`。
- 材质：浮层控件 iOS material 毛玻璃（blur+saturate 180%）；圆角卡 12、胶囊 999、图标块 7、开关 51×31、图标块 29pt。
- 按压反馈：可点元素弹簧缩放（cubic-bezier(.34,1.56,.64,1) ≈ `.scaleEffect(0.95)` + `.spring(response:0.3, dampingFraction:0.6)`）。
- 科技风点缀（克制）：渐变强调（「施工中」大字 `#FFD60A→#FF9F0A→#FF6B00`、栏目选中 `#FF8A28→#FF5A00`）、快门环外发光+呼吸环（禁用不转）、取景器四角 L 型角标（26pt 白）、录制红点脉冲 1.2s、统计卡渐变描边、设置图标玻璃高光、大标题渐变字。
- 字号：大标题 34、正文 17、卡标题 10/值 13.5、倒计时 110、「施工中」水印大字 26。

## 4 功能总清单

### 5.1 拍照页（核心屏，C 信息前置工作台）
- 取景器：AVFoundation 自建会话（CameraSession + AVCaptureVideoPreviewLayer，`layerClass` 直设）；四态处理（permission granted/denied/unavailable/unknown）。
- **信息前置卡常驻**：竖屏 2×2（检查项卡：点击展开 TextField，空态灰字「现场填写或拍后补录」；栏目卡：Menu 直选九栏目，值黄色；工程卡/地点卡只读，「未命名工程/未选择地点」降级态）→横屏收单行四卡。每卡 48pt、material 底、右 ›/▾。
- **水印实时预览**：同源等比（§5.2），竖屏右下（bottomTrailing，底部留 240）、横屏卡下（topLeading，顶部留 132，行数按 H−272 截）。设计稿水印首行是「施工中」渐变大字（**v3 未实现过——这次要做**：成图+预览都要有这条状态行）。
- **快门行**：左「快拍」键（bolt.fill，点击=拍照后**直接归档不进确认页**）+ 中快门圆（80pt 橙环 4pt + 白芯 62）+ 右「录像」键（video.fill，点按开始/停止）；**长按快门 0.3s 也对齐录像、松手停止**。必填未填时**三键一起禁用**（38%）。
- **九栏目条常驻**（胶囊横滑，选中橙底白字）：日常巡检/隐患记录/整改前/整改后/班前教育/特种设备/临边洞口/消防动火/文明施工。
- **顶栏**：闪光灯、前后置切换、手电（flashlight/bolt.badge）、画幅 16:9/4:3、辅助组（定时 0/3/10s、网格线、水平仪——ACCELEROMETER 倾角线）。
- **变焦**：右侧竖排徽章 1.0×/2.0×/4.0× + 捏合变焦（基准×倍数，防累计）；**点按对焦**（`captureDevicePointConverted` 官方映射 + 黄框）。
- **三态**：倒计时（110pt 大数字发光居中，再点快门取消，三键禁）；录像中（红点脉冲 + `00:47` 计时胶囊 + 暂停/继续 ⏸/▶ 黄 + 快门变停止）；必填禁用（检查项卡红框红字「点击填写后才能拍摄」）。
- **设置联动开关**：快拍模式（跳过确认页）、4K 视频、录像静音、定时、网格、水平仪。
- 左上/角：最近一张缩略图进图库；开屏广告接口（SplashAdProviding）。

### 5.2 水印（CSCore 渲染 + 前端入口）
- **所见即所得硬约束**：取景器预览与成图同一公式同源——`WatermarkPreviewMetrics(layout:previewSize:)`（字号=24×预览宽/1080、行高 1.4×、maxLineWidth=宽−2×inset(4%,夹12..32)），行数截断 `maxVisibleLines(canvasHeight:)` 与渲染器 `Int(usable/lineHeight)` 同式；成图走 `WatermarkLayout.scaledForImageWidth(画幅宽)`（参考宽 1080、`defaultFontSize=24`）。
- **字段全清单**（`WatermarkFieldCatalog`）：时间（到秒）±精度、天气（温度/湿度/风力/PM2.5，开关默认关+断网隐藏）、经纬度、地址（逆地理）、**小地图**（OSM z16 瓦片，`Capture.mapTileData` 落库，开关默认关）、工程名称、施工地点、检查项、拍摄人、海拔、方位角、自定义文案（extraLines）。
- 可选与排序 `fieldOrder`（设置→水印字段）；**模板库**（WatermarkTemplatePicker，模板全量）；**水印样式**（位置 top/bottom、字号倍数 0.5–2.0、底衬透明度、文字颜色 hex、`WatermarkStyleSheet`）；**QR 码防伪**（QRCodeRenderer）；**重烧水印**（WatermarkRebaker，编辑后重烧当前设置，批量确认弹层）。
- 可信时间：`TimeSync`（HTTP Date 三源中位）校准、`TimeSync.statusText` 显示。

### 5.3 确认页 / 视频确认页
- 拍后确认：大图预览（**=成图渲染，改栏目/检查项后同函数重渲**）、栏目/检查项可改、重拍、确认归档（isArchived 手选）、`interactiveDismissDisabled`。
- 视频确认同理（时长显示、重录删临时文件防明文残留）。
- 快拍/快拍模式开启时跳过确认页直存。

### 5.4 图库（台账）
- NavigationStack 大标题「图库」+ 右上「选择」。
- 分组 segmented：日期/工程/栏目（`Picker(.segmented)`）。
- **统计条三卡**：今日（isDateInToday）/ 待归档（`!isArchived`）/ 隐患（`categoryId==hazard.rawValue`）。
- **待归档提示条**：有未归档时显示「N 张待归档 · 拍了还没确认 / 去归档 ›」橙底——点击过滤只看未归档（toggle）。
- **九栏目 chips 常驻**（全部+九栏，单选切换）。
- **网格 3 列**（只留网格——列表视图已按用户要求删除）：按天/工程/栏目分组 dayhead（`今天 · 12月15日（12 张）`）、时间角标、隐患格 ⚠；缩略图读 `Caches/thumbs/` 明文缓存（不解密，性能）。
- **双指捏合三级缩放**：全部↔月↔年（系统图库手感）。
- **多选批量栏**：分享 / 存相册（批量导出相册）/ ZIP / 移动（folder 图标）/ 删除（trash 红）——勾选圈 systemBlue。
- 入口：最近删除（回收站）、扫码校验（VerifyView）、导出 PDF 项目包（ExportSheet）、搜索。
- 空状态 + 筛选空态。

### 5.5 详情
- 分页：`ScrollView(.horizontal)` + `.scrollTargetBehavior(.paging)` + `.scrollPosition(id:)`，放大态 `.scrollDisabled(true)`（放大后单指=平移不翻页）。
- **手势规格（逐条验收）**：① 捏合以双指中点为锚 1×–8×（旧实现 4× 有差距，按 8×）；② 双击 1×↔2.5×，以点击点为锚；③ 放大后单指平移（边缘回弹）不翻页；④ 1× 横拖翻页（邻页预览+弹簧）；⑤ 下拉关闭（dismissProgress 跟随，过阈值才关）；⑥ 翻页计数与信息即时跟随；⑦ 信息卡拖动调高（可选/进阶）；⑧ 网格滚动惯性回弹。
- **常驻信息面板**（`safeAreaInset(edge:.bottom)`，`.ultraThinMaterial`）：栏目（橙bold）/检查项/位置(±精度)/工程·地点/时间/天气 六行；完整字段（SHA-256 前缀/地址/坐标/文件数/备注）点「信息」开 sheet。
- 原图↔水印图切换（ImageLoader 解密链路）；视频用 AVPlayer（时长角标）。
- 工具栏：分享 / 存相册 / 编辑（CaptureEditSheet）/ 删除（底部 bar，confirmation）；`3 / 12` 计数。

### 5.6 相簿
- 按拍摄时快照分组（工程/地点成册）；待归档置顶入口；套内条目列表。
### 5.7 搜索
- 关键词搜索（检查项/工程/地点/栏目…），点击进详情。
### 5.8 设置（insetGrouped，29pt 彩色圆角方块+白 SF Symbol，行间距 12）
- 拍摄人姓名（TextField，烧录进水印）
- 拍摄组 9 行：必须填检查项(orange checkmark.circle.fill)/水印显示天气(blue cloud.sun.fill)/水印字段(red text.alignleft)/水印模板(cyan paintbrush.fill)/可信时间(indigo clock.fill)/小地图(green map.fill)/快拍模式(purple bolt.fill)/录制 4K(pink video.fill)/录像静音(gray mic.slash.fill)
- 隐私与安全：Face ID 启动解锁(indigo faceid)
- iCloud 同步(blue icloud.fill，CloudSyncService 状态文案；未开通能力置灰并如实说明)
- 工程与地点管理（新建工程/默认/左滑删除/地点列表）
- 关于：版本(info.circle.fill)/照片存储(green lock.fill「仅本机，加密」)/网络(gray wifi「仅逆地理编码」)
### 5.9 弹层
- 编辑（备注/栏目/检查项）、移动到（工程/地点选择）、最近删除（恢复/彻底删除）、水印字段排序、水印样式、水印模板、分享 sheet、视频播放。
### 5.10 导出
- PDF 报告（当前筛选或全量口径要明确）/项目包 ZIP（ZipWriter store-only）/分享（ShareLink）/**批量存相册**（PhotoLibraryAdd 权限文案已在 Info）。
### 5.11 扫码校验 Verify
- 扫水印 QR → 校验哈希与库内记录匹配（防伪）。
### 5.12 安全
- Face ID 启动锁（LockGate，冷启动验证；切前台不重验）/Device passcode 回退。
- 加密入库：Keychain 主密钥→AES-GCM；FileProtection `.complete`；isExcludedFromBackup。
### 5.13 团队 / iCloud
- `Team/TeamModels` 已存在：团队协作/成员管理/打卡考勤/审批流**预留接口**即可（不实现 UI 流程）。
- iCloud 同步开关只打布尔 + 状态文案（同旧实现）。
### 5.14 开屏广告
- 只留接口（SplashAdProviding/SplashAdService，provider nil 直通）—不接任何广告 SDK。
### 5.15 校时
- TimeSync HTTP Date 三源中位；失败静默保偏移；设置「可信时间」点击重校。

### 5.16 LockedCameraCapture 锁屏快拍（必须重建，三 target）
1. **`Shared/CaptureIntent.swift`**：`struct CaptureIntent: AppIntent, CameraCaptureIntent`（iOS 18+，`static var title`/`description`/`openAppWhenRun = true`；`perform()` 返回 `.result()`）。**必须同时编进 主 App / 拍摄扩展 / 控件 三个 target**（target sources 里都含 `Shared`）。
2. **`ControlWidget/CaptureControl.swift`**（WidgetKit，iOS 18）：`@main struct CaptureControl: ControlWidget`，`StaticControlConfiguration(kind: "com.nq9831.ConstructionSafetyCamera.capture")` → `ControlWidgetButton(action: CaptureIntent()) { Label("拍照取证", systemImage: "camera.viewfinder") }`；Info.plist `NSExtension.NSExtensionPointIdentifier = com.apple.widgetkit-extension`。
3. **`Extension/SecureCaptureExtension.swift`**（`extensionkit-extension`，iOS 18）：`@main struct …: LockedCameraCaptureExtension { var body: some LockedCameraCaptureExtensionScene { LockedCameraCaptureUIScene { session in … } } }`。Info.plist 只写 `EXAppExtensionAttributes.EXExtensionPointIdentifier = com.apple.securecapture`（**不能加 NSExtension 字典**，否则「设置>相机>相机控制」里看不到本 App）。UI：自建 CameraSession 取景 + 快门按钮 + **必须挂 `AVCaptureEventInteraction`**（否则系统立刻终止扩展）+ 拍完写 `session.sessionContentURL`（atomic）+ `session.openApplication(for: NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture))`。
4. **主 App 收件**：`ExtensionCaptureImporter`——冷启动 `importPending`（遍历积压）+ 常驻 `observe`（sessionContentUpdates）；文件交给既有加密入库管线；成功后 `invalidate` 释放 URL。`.task { if #available(iOS 18.0) { … } }` 挂到根。
5. 坑：Intent 三 target 缺一入口不出现；无相机权限的 App 在「设置>相机>相机控制」灰显（需先在 App 内授权）；**必须真机**；锁屏扩展只能读当前会话写入的照片。
6. project.yml target 定义（已删、重建参考）：
   - `SecureCapture`: type `extensionkit-extension`, deploymentTarget 18.0, sources: Extension + Shared + 相机管线文件
   - `CaptureControl`: type `app-extension`, deploymentTarget 18.0, sources: ControlWidget + Shared, info NSExtension widgetkit-extension
   - 主 target dependencies 都要 `embed: true`

## 5 真机踩坑（现象经真机截图复现；240/132/272 等数值为修复方向值，未终验可微调）
1. **水印预览别叠控件**：竖屏 bottomTrailing + `.padding(.bottom, 240)`；横屏 topLeading + `.padding(.top, 132)` + 行数按 `H−272` 截。
2. **SwiftUI 修饰顺序：`.padding(.top,N)` 必须在 `.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:)` 之前**——反了内容被推出可见区（水印消失事故）。
3. 预览行唯一来源 `WatermarkLayout.resolvedLineTexts(for:)` + `prefix(maxVisibleLines…)`——别自己筛。
4. 旋转三件套：`AVCaptureDevice.RotationCoordinator`（didMoveToWindow 后建、KVO 主队列、换镜头重建绑定）→ previewLayer.connection.videoRotationAngle + 照片/录像 connection 的 captureAngle；**系统方向锁下横屏**＝`AppDelegate.application(_:supportedInterfaceOrientationsFor:)` + `UIWindowScene.requestGeometryUpdate(.iOS(interfaceOrientations:))`（90→portrait、0/180→landscape，离开相机页回 .portrait）。
5. 摄像头 `captureDevicePointConverted` 做对焦坐标映射（别手算）。
6. `.toolbar(.hidden, for: .tabBar)` 选择态隐藏 tab；`.automatic` 而不是 `.visible`（真机曾整页空白）。
7. 检查项为空拍的照片也必须能显示（曾因预览 guard 卡「加载中」）。

## 6 验收
1. `swift test` 244 绿；模拟器+真机 BUILD SUCCEEDED。
2. 真机：横持整页横转（**系统方向锁开着也转**）；横拍水印横排；预览不叠任何控件；图库统计条/chips/待归档条；详情信息面板+手势；设置图标块；LockedCameraCapture 在「设置>相机>相机控制」可见、锁屏能拉起扩展、拍完回主 App 入库。
3. 真机截图对照 `docs/design-proposal-v2.html` 逐屏检查（截图通道见 §1）。

## 7 参考
- 旋转：Apple 示例 *Supporting device rotation in your camera app*（RotationCoordinator 两角度、KVO 主队列、单 device 绑定）。
- 锁屏拍摄：LockedCameraCapture 文档（Creating a camera experience for the Lock Screen）+ AVCam 示例（Capture Extension + Control Center Extension 两 target）。
- 图库手势：`MagnifyGesture` / `scrollTargetBehavior(.paging)` / `scrollPosition(id:)` / `scrollDisabled`。
- 头像对照：`docs/design-shots/01-camera.png…07-settings.png`（Chrome headless 渲染的设计稿七屏 PNG）。
