# Construction Safety Camera — SwiftUI 前端重写提示词

> 把下面整段交给新模型。设计稿可视化版：`docs/design-proposal-v2.html`（浏览器打开，七屏 + 科技风 + 修复层全在里面）。

---

## 任务

为 iOS 施工取证相机 **Construction Safety Camera** 从零重写 SwiftUI 前端（`App/` 目录上一轮已删除，见 commits `9f939d9`/`d6f7c40`）。按 `docs/design-proposal-v2.html` 的七屏设计 + iOS 设计语言实现。真机验收。

## 项目事实（先读再动手）

- 仓库：`/Users/hc/Documents/Construction-Safety-Camera Public`（唯一远端 GitHub `nq9831-ops/Construction-Safety-Camera`，main）。
- **逻辑层 `Sources/CSCore` 已存在且 244 测试全绿——直接复用，别重写**：`WatermarkLayout`（`defaultFontSize=24`、`referenceWidth=1080`、`scaledForImageWidth`）、`WatermarkPreviewMetrics`（纯等比：factor=previewWidth/1080，`maxVisibleLines(canvasHeight:)` 与渲染器同公式）、`WatermarkRenderer`、`Capture` 模型（`categoryId`/`itemName`/`projectNameSnapshot`/`siteNameSnapshot`/`capturedAt`/`lat`/`lng`/`locationAccuracy`/`weatherText`/`isArchived: Bool`(L76)/`deletedAt`）、AES-GCM 加密管线、PDF 导出、`TimeSync`、`BuiltInCategory.hazard` 等。
- **扩展已存在可编译依赖**：`Extension/SecureCaptureExtension.swift`（LockedCameraCapture 锁屏拍摄扩展，sources 引用 `App/Camera/{CameraSession,CameraPreview,CameraLaunchCoordinator,AssetWriterRecorder}.swift`——这四行现被注释，重建 `App/Camera/` 后按 `project.yml` 注释原文恢复）、`ControlWidget/CaptureControl.swift`（ControlWidgetButton(action: CaptureIntent)）、`Shared/CaptureIntent.swift`（同时 AppIntent + CameraCaptureIntent，三 target 共享）。
- 构建：`xcodegen generate`（已装）+ `xcodebuild`。真机 `00008150-001E15A40133C01C`（iPhone 17 Pro），`xcrun devicectl device install app` + `process launch`。**模拟器无摄像头，相机功能只能真机验。**
- 真机截图验证通道（沿用）：`UITests/ScreenShotsTests.testCaptureAllScreens` 走 XCUIScreen.main 截图 → `xcodebuild test -only-testing:AppUITests/ScreenShotsTests` → `xcrun xcresulttool export attachments --path X.xcresult --output-path Y`。
- 硬约束（用户长期指令）：严格遵守 iOS/HIG；不重复造轮子（用系统 API：LazyVGrid、scrollTargetBehavior(.paging)、MagnifyGesture、RotationCoordinator 等）；**绝不出现相册选择器/外部导图入口**（s6）；兼顾 iPhone SE/13 mini 小屏（375 宽）；纯本地存储。

## 设计语言（设计稿 CSS :root 的 exact 值）

- 色板：背景 `#000`（Tokens bgBase.dark）、面板 `#1C1C1E`、次级面板 `#2C2C2E`、分隔 `rgba(84,84,88,.6)`、文字 `#fff` / 次级 `rgba(235,235,245,.6)`、accent `#0A84FF`、success `#30D158`、danger `#FF453A`、**品牌橙 `#FF6B00`**（栏目选中/主强调）、yellow `#FFD60A`。
- 材质：浮层控件用 iOS material 毛玻璃（blur+saturate 180%）；圆角卡 12、胶囊 999、图标块 7。
- 按压反馈：所有可点元素 `:active` 弹簧缩放（cubic-bezier(.34,1.56,.64,1)，≈ SwiftUI `.scaleEffect(pressed ? 0.95 : 1)` 配 `.spring(response:0.3,dampingFraction:0.6)`）。
- 科技风点缀（克制，不喧宾夺主）：渐变强调（「施工中」大字 `#FFD60A→#FF9F0A→#FF6B00` 渐变、栏目选中 `#FF8A28→#FF5A00`）、快门环外发光+呼吸环（禁用态不转）、取景器四角角标（白色 L 型 26pt，竖屏 inset 卡下、横屏 92/22）、录制红点脉冲（1.2s）、统计卡渐变描边、设置图标玻璃高光、大标题渐变字。
- 字号阶梯：大标题 34、正文 17、卡标题 10/值 13.5、「施工中」水印大字 26。

## 七屏规格（逐屏照 `design-proposal-v2.html` 的 #s1…#s7）

### ① 拍照页·竖屏（C 信息前置工作台 — 核心屏）
- 顶部系统控件行（闪光/切镜头/手电/画幅 16:9）。
- **信息前置两行卡（常驻 2×2）**：行1 = 检查项卡（点击→展开面板填 `TextField`；空态灰字「现场填写或拍后补录」）+ 栏目卡（Menu 直选九栏目，值黄色 `#FFD60A`）；行2 = 工程卡（`projectNameSnapshot` 或「未命名工程」）+ 地点卡（`siteNameSnapshot` 或「未选择地点」）。每卡 48pt 高、material 底、标题 10pt 次要色 + 值 13.5pt semibold、右侧 ›/▾。
- **水印实时预览**（见「同源」）：右下角（bottomTrailing），六行+「施工中」大字；底衬黑色 60%、文字白。
- **快门行**：`快拍`（左，bolt.fill，点击=拍照直归档跳过确认）+ 快门圆（中 80pt 橙环 4pt+白芯 62）+ `录像`（右，video.fill，点按切换开始/停止）；长按快门 0.3s 也开始录像、松手停止。禁用态（必填未填时）三键一起置灰（38% opacity）。
- **九栏目胶囊条常驻**（底部，横滑，选中橙底白字）：日常巡检/隐患记录/整改前/整改后/班前教育/特种设备/临边洞口/消防动火/文明施工。
- 右侧竖排变焦徽章 1.0×/2.0×/4.0×（当前档白底黑字）；对焦黄框。

### ② 拍照页·横屏（自动）
- 四卡收成**单行四卡**；水印按横画幅重排（`scaledForImageWidth(横宽)` 自动放大字号）；快门行竖排在右列。
- **方向处理（官方 API，已验）**：`AVCaptureDevice.RotationCoordinator`（iOS 17）在 previewLayer 进 window 后（didMoveToWindow）创建，KVO 双角度——preview 角设 `previewLayer.connection.videoRotationAngle`；capture 角存 `CameraSession.captureRotationAngle` 并设到 photoOutput connection 与 recorder videoOutput connection；换前后镜头要重建绑定。
- **系统方向锁也要横**：`AppDelegate.application(_:supportedInterfaceOrientationsFor:)` 返回可控 mask + 角度变化时 `windowScene.requestGeometryUpdate(.iOS(interfaceOrientations:))`（iOS 16+）。映射：capture angle 90→`.portrait`、0/180→`.landscape`。离开相机页恢复 `.portrait`。Info.plist 已含 landscape（project.yml）。

### ③ 拍照页三态
- 倒计时：110pt 大数字压屏中央（发光），再点快门取消，三键禁用。
- 录像中：红点脉冲 + `00:47` 计时胶囊 + 暂停/继续键（⏸/▶ 黄）；快门变停止。
- 必填禁用：检查项卡红框红字「点击填写后才能拍摄」，三键一起 `.disabled`。

### ④ 所见即所得（强约束）
- 预览与成图必须**同一公式同源**：`WatermarkPreviewMetrics(layout:previewSize:)`（CSCore 已有）→ 字号 = 24×(预览宽/1080)、行高 1.4×、maxLineWidth = 宽−2×inset(4%，夹 12..32)；行数截断 = `maxVisibleLines(canvasHeight:)` 与渲染器 `Int(usable/lineHeight)` 同式。
- **真机踩坑（现象经真机截图复现；240/132/272 等数值为修复方向值，修复后未经真机终验——以「不重叠」为准可微调）**：
  1. 竖屏预览放 `bottomTrailing` 且 **`.padding(.bottom, 240)`** 让开快门区+栏目条；横屏放 `topLeading` + `.padding(.top, 132)`，行数按 `canvasHeight = H − 272` 截。
  2. **SwiftUI 修饰顺序：`.padding(.top,N)` 必须写在 `.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:)` 之前**——顺序反了内容被推出可见区（水印直接消失，真机踩过）。
  3. 预览行用 `allLines.prefix(...)`——`WatermarkLayout.resolvedLineTexts(for:)` 是唯一行来源，不自己筛。

### ⑤ 图库（工作台式）
- 大标题「图库」+ 右上「选择」（多选态）；分段控件（日期/工程/栏目，`Picker(.segmented)`）。
- **筛选 chips 常驻**（全部 + 九栏目，点选即过滤，再点取消）。
- **统计条三卡**：今日（isDateInToday）/ 待归档（`!isArchived`）/ 隐患（`categoryId == hazard.rawValue`）——数字 19pt。
- **待归档提示条**（有未归档时显示）：「N 张待归档 · 拍了还没确认 / 去归档 ›」橙底 12%——点击只过滤未归档（toggle 回全部）。
- 按天分组网格 3 列（`今天 · 12月15日（12 张）` dayhead；缩略图右下角时间角标；隐患格 ⚠）。多选批量态：勾选圈 systemBlue、底部批量栏（分享/存相册/ZIP/移动/删除，SVG 线性图标，移动=`folder` 删除=`trash` 红）。

### ⑥ 详情
- 上大图（分页 ScrollView + `.scrollTargetBehavior(.paging)`、放大态 `scrollDisabled(isZoomed)`）+ 下常驻信息面板（`safeAreaInset(edge:.bottom)`，`.ultraThinMaterial`）：**栏目（橙bold）/检查项/位置(±精度)/工程·地点/时间/天气** 六行（行 label 12pt 次要色 + 值 12.5pt，行距 5）。
- 手势规格（对齐系统图库）：捏合以双指中点为锚 1×–8×（旧实现 4× 可调）；双击 1×↔2.5× 点击点为锚；放大后单指平移不翻页；1× 横拖翻页；下拉关闭（dismissProgress 跟随）；翻页信息即时跟随。
- 工具栏：分享/存相册/编辑（上）、删除（底）；计数 `3 / 12`。

### ⑦ 设置（insetGrouped）
- 大标题「设置」+ 分组卡片 + **29pt 彩色圆角方块（圆角 7）+ 白色 SF Symbol 图标块**（`SettingsIconBlock`/`SettingsIconTitle` 模式，图标配 12pt 文字，行间距 12）：
  - 拍摄人：TextField 姓名
  - 拍摄组：必须填检查项(orange checkmark.circle.fill)/水印显示天气(blue cloud.sun.fill)/水印字段(red text.alignleft)/水印模板(cyan paintbrush.fill)/可信时间(indigo clock.fill)/小地图(green map.fill)/快拍模式(purple bolt.fill)/录制 4K(pink video.fill)/录像静音(gray mic.slash.fill)
  - 隐私与安全：Face ID 解锁(indigo faceid)
  - iCloud 同步(blue icloud.fill)
  - 关于：版本(gray info.circle.fill)/照片存储(green lock.fill)/网络(gray wifi)
- 开关 51×31 系统样式；行尾 chevron。

## 验收

1. `swift test`（CSCore 244 全绿）+ `xcodebuild` 模拟+真机 BUILD SUCCEEDED。
2. 真机装机后：横持整页横转（**系统方向锁开着也要转**）；横拍水印横排；取景器水印预览位置=设计稿（竖屏右下、横屏卡下、不与任何控件重叠）；图库统计条/chips/待归档条；详情常驻信息面板；设置彩色图标块。
3. 真机截图对照 `docs/design-proposal-v2.html` 逐屏检查（UITest 截图通道见上）。

## 参考（已核实可用的官方做法）

- 旋转：Apple 示例 *Supporting device rotation in your camera app*（`AVCaptureDevice.RotationCoordinator`，`videoRotationAngleForHorizonLevelPreview/Capture`，KVO 主队列，coordinator 绑定单 device）。
- 图库手势：系统 `MagnifyGesture`、`scrollTargetBehavior(.paging)`、`scrollPosition(id:)`。
- 锁屏拍摄：LockedCameraCapture 三组件已在仓库（Extension/、ControlWidget/、Shared/），别重写，恢复 App/Camera 四个源文件引用即可。
