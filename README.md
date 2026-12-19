# 施工相机·安全员（Construction Safety Camera）

面向专职安全员的**施工安全影像日志**。App 显示名「施工相机·安全员」。

## 产品定位

三条不可妥协的约束：

| 约束 | 含义 |
| --- | --- |
| **只允许实拍** | 无相册入口，影像只能来自相机现场采集，杜绝事后补图 |
| **九栏目即拍摄分类** | 拍摄时即完成归类，归类是拍摄动作的一部分，不留事后整理负担 |
| **全链路离线可用** | 拍摄、归档、哈希、PDF、项目包在无网络环境下完整可用 |

## 仓库

- 唯一远端：`https://github.com/nq9831-ops/Construction-Safety-Camera.git`
- 主分支：`main`
- 本项目所有提交推送到该仓库。

## 怎么跑起来

### 环境要求

| 项 | 版本 | 说明 |
| --- | --- | --- |
| macOS | 14+ | |
| Xcode | 27+ | 提供 iOS 27 SDK 与模拟器 |
| XcodeGen | 2.49+ | **必需**，`brew install xcodegen` |

工程文件 `ConstructionSafetyCamera.xcodeproj` **不入库**——它由 `project.yml` 生成，避免手写 pbxproj 的 UUID 冲突与合并灾难。**克隆后必须先生成工程**，否则 Xcode 打不开。

### 首次构建

```bash
brew install xcodegen      # 仅首次
xcodegen generate          # 生成 .xcodeproj
```

### 跑逻辑层测试（不需要 iOS 设备）

```bash
swift test
```

`CSCore` 不依赖 UIKit / SwiftUI / AVFoundation，可直接在 macOS 上跑，当前 37 个测试文件、257 个用例。

App 层的 iOS 单测在 `Tests/AppTests`（视频水印合成器等依赖 AVFoundation 的逻辑），需要模拟器：

```bash
xcodebuild test -project ConstructionSafetyCamera.xcodeproj \
  -scheme ConstructionSafetyCamera \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:AppTests
```

### 构建 App

```bash
# 模拟器
xcodebuild -project ConstructionSafetyCamera.xcodeproj \
  -scheme ConstructionSafetyCamera \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# 真机（需先在 Xcode → Settings → Accounts 登录 Apple ID）
xcodebuild -project ConstructionSafetyCamera.xcodeproj \
  -scheme ConstructionSafetyCamera \
  -destination 'id=<设备 UDID>' \
  -allowProvisioningUpdates build
```

真机安装与启动：

```bash
xcrun devicectl device install app --device <UDID> <path-to-.app>
xcrun devicectl device process launch --device <UDID> com.nq9831.ConstructionSafetyCamera
```

### 逐屏截图（UI 自动化）

`UITests/ScreenshotTests.swift` 按七屏主流程逐屏截图，对照 `docs/design-proposal-v2.html` 验收。模拟器没有摄像头，拍照页只能看布局；**相机相关的验收必须在真机上跑**（手机需解锁）。

```bash
xcodebuild test -project ConstructionSafetyCamera.xcodeproj \
  -scheme ConstructionSafetyCamera \
  -destination 'id=<设备 UDID>' -allowProvisioningUpdates \
  -only-testing:AppUITests/ScreenshotTests \
  -resultBundlePath shots.xcresult
xcrun xcresulttool export attachments --path shots.xcresult --output-path shots
```

用例以 `-uitest-seed` 启动：图库为空时灌入演示记录（已存在则跳过）。**清空已有数据是破坏性操作**，只有显式设置 `TEST_RUNNER_UITEST_RESET=1` 才会带 `-uitest-reset`。首次引导用例 `testOnboarding` 依赖这个开关，没设时自动跳过；其余用例（逐屏截图、横屏拍照页、详情翻页回归 `testDetailPaging`）不需要。

### 真机常见卡点

1. **`No Account for Team`** —— `project.yml` 的 `DEVELOPMENT_TEAM` 必须与 Xcode 里**已登录账号**的 teamID 一致，而不是钥匙串里某张证书的团队号。查已登录账号：
   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier
   ```
2. **`has not been explicitly trusted`** —— 手机上 设置 → 通用 → VPN与设备管理 → 开发者 App → 信任对应证书。
3. **`maximum number of installed apps using a free developer profile`** —— 免费 Apple ID 最多同时装 3 个自签 App，需删掉旧的腾名额。

## 目录结构

```
├── Package.swift              # SPM：CSCore 逻辑层
├── Sources/CSCore/            # 不依赖 UIKit，可在 macOS 上测
│   ├── Models/                # 12 个 SwiftData 实体
│   ├── Crypto/                # AES-GCM、Keychain、原子文件写入
│   ├── Watermark/             # CoreText 水印合成（含「施工中」渐变状态行）
│   ├── Export/                # PDF、地图深链、缩略图
│   ├── Capture/               # 拍摄流水线
│   ├── Storage/               # ModelContainer 工厂
│   └── DesignSystem/          # 视觉 token
├── App/                       # 主 App：SwiftUI + AVFoundation（iOS 专属）
│   ├── Camera/                # 采集会话、预览层、录像写入
│   ├── Screens/               # 拍照 / 确认 / 图库 / 相簿 / 搜索 / 详情 / 设置 / 导出工具
│   ├── Services/              # 定位、天气、地图瓦片、校时、图片加载
│   ├── DesignSystem/          # token → SwiftUI 映射
│   ├── Security/              # Face ID 启动锁
│   ├── Splash/                # 开屏广告接口（默认零成本直通）
│   └── AppEnvironment.swift   # 环境对象：容器、存储、业务操作
├── Extension/                 # 锁屏快拍扩展（LockedCameraCapture）
├── ControlWidget/             # 控制中心「拍照取证」控件
├── Shared/                    # CaptureIntent 等主 App 与扩展共用的源码
├── Tests/CSCoreTests/
├── Tests/AppTests/            # App 层 iOS 单测（视频水印合成器等）
├── UITests/                   # 逐屏截图 + 详情翻页回归用例
├── docs/                      # 设计文档，见下
└── project.yml                # XcodeGen 工程描述（主 App / 两个扩展 / 两个测试 target）
```

**依赖方向铁律：`App → CSCore`，绝不反向。** `Sources/CSCore/` 内不得出现 `import UIKit` / `SwiftUI` / `AppKit`——这是逻辑层能在 macOS 上验证的前提。

## 文档

| 文档 | 内容 |
| --- | --- |
| [`docs/README.md`](docs/README.md) | 文档索引与权威顺序 |
| [`docs/prd.md`](docs/prd.md) | 需求原文 |
| [`docs/architecture.md`](docs/architecture.md) | 三约束、分层、数据模型 |
| [`docs/roadmap.md`](docs/roadmap.md) | 功能清单、分波、验证边界、PRD 修正 |
| [`docs/ui-design.md`](docs/ui-design.md) | UI 设计系统与竞品实测 |

## 当前状态

前端按 `docs/design-proposal-v2.html` 七屏设计整体重写（功能清单见 `docs/frontend-rewrite-prompt.md`）。

| 模块 | 状态 |
| --- | --- |
| 数据模型 | 12 实体（新增内置检查项 `ChecklistItem`） |
| 加密文件层 | 完成（AES-GCM + Keychain + 原子写入） |
| 水印合成 | 完成（CoreText，含字体缺失回退、渐变「施工中」状态行） |
| PDF / 地图深链 / 缩略图 | 完成 |
| 拍摄流水线 | 完成（含删除链路，可在 `swift test` 覆盖） |
| 相机页 | 完成：取景、快拍 / 快门 / 录像（长按 0.3 秒起录、暂停续录、**手指按下即拍**）、前后置、闪光灯、手电筒、变焦、点按对焦（结束后自动回到连续对焦）、水平仪、网格线、九栏目；连拍最多 3 张同时在途，拍后处理（哈希 / 加密 / 水印 / 缩略图）全部在后台执行器，不卡界面 |
| 取景器 | 按**成片比例完整显示**（不足处留黑边，系统相机同款），取景范围 = 成片范围；同源水印预览与成图逐项同比例（内边距、行高、二维码 / 小地图位置都用渲染器同一公式）；信息收成一颗「拍摄信息」胶囊（竖屏一行、横屏上方窄带），控件全部落在画面之外 |
| 云备份与恢复 | 完成：通过系统「文件」App 选择文件夹（iCloud 云盘或任何接入「文件」的网盘），全部数据（含照片、视频，AES 加密）增量备份与按 id 非破坏性恢复，App 内显示导出 / 恢复进度；备份密码（PBKDF2 封装主密钥）用于在新手机上恢复。远程上传下载进度由系统 / 网盘 App 显示；CloudKit 自动同步待付费开发者账号后加入 |
| 拍后确认页 | 完成 |
| 水印字段自由选择 / 样式 / 模板 / 重烧 | 完成；底衬默认 0%（出厂不带黑底），状态大字「施工中」可在「水印样式」自定义（预设 + 任意字） |
| 视频水印 | 完成：拍后在手机后台烧录（AVAssetReader / AVAssetWriter 逐帧合成，与照片同一渲染器出水印层），烧完自动换带水印封面；杀进程后启动自动补烧 |
| 图库 | 完成：大标题、分组、统计三卡、待归档条、栏目筛选、三列网格、捏合三级缩放、多选批量操作、最近删除 |
| 相簿、搜索、详情 | 完成；详情在当前列表内左右翻页（图库按当前筛选、搜索按结果、相簿按该相簿），1× 横滑翻页、放大后单指平移不翻页、下拉关闭 |
| 设置、工程与地点管理 | 完成；新增「外观」主题（跟随系统 / 浅色 / 深色）与「使用引导」重放入口 |
| 内置数据 | 九栏目 + 每栏目常用检查项词库（可点选、可「存为常用」，内置词条不可删） |
| 首次运行引导 | 四页使用引导（只允许实拍 / 九栏目 / 水印归档 / 数据只在本机），看完或跳过只出现一次 |
| App 图标 | 安全员装备组合：安全帽 + 胸挂取证相机（`Scripts/render-app-icon.swift` 矢量栅格化，深石墨底 + 品牌橙点缀，浅/深两套） |
| 导出（PDF / ZIP / 分享 / 存相册）、扫码校验 | 完成 |
| Face ID 启动锁 | 完成（仅冷启动时锁定） |
| 锁屏快拍扩展 | 完成（LockedCameraCapture 扩展 + Control Widget / `CameraCaptureIntent`），入口是否出现需真机上手动确认 |
| 团队协作 | 预留入口（未实现，本版本是单人取证工具）；真正的 iCloud 同步待付费开发者账号后用 CloudKit 实现 |
| UI 测试 | 逐屏截图用例 + 详情翻页回归 + 首次引导回归 + 云备份分组回归 `UITests/ScreenshotTests.swift`（引导用例需 `TEST_RUNNER_UITEST_RESET=1`） |
| 可运行测试 | `swift test --disable-sandbox` 全绿（CSCoreTests 492 + MacStationCoreTests 43 = 535 用例，含云备份内核、证据链、备份健康度）；`Tests/AppTests` 在模拟器上跑 App 层单测（视频水印合成器、相机拍照设置、隐患状态展示等 17 个）；真机待验见 `docs/device-checklist.md` |

## 持续集成与真机推送脚本

- `.github/workflows/ci.yml`：push/PR 到 `main` 触发，macOS runner 上依次跑 `swift test` → 向量冻结校验 → `xcodegen generate` → iOS 模拟器构建（`generic/platform=iOS Simulator`，不依赖具体模拟器型号）。
- `Scripts/check-vectors.sh`：在临时目录重跑 `csc-vectors` 生成器并与 `docs/vectors/` 语义比对（文件清单、明文参照、manifest/key.wrap 去随机字段、样本自洽性），保证跨平台测试向量未被误改。
- `Scripts/push-device.sh`：真机推送防呆脚本（默认设备 UDID `00008150-001E15A40133C01C`）。检查工作区 → 递增 `project.yml` 的 `CURRENT_PROJECT_VERSION`（`--no-bump` 跳过）→ `xcodegen generate` → `-target ConstructionSafetyCamera -sdk iphoneos` 构建 → 校验二进制时间戳 / 关键符号 / `CFBundleVersion` 防旧包 → 安装（默认不启动，`--launch` 才启动；`--build-only` 只构建校验）。
- 本机沙箱环境注意：`swift test` 需加 `--disable-sandbox`；xcodebuild 需 `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'`，必要时先 `defaults write com.apple.dt.Xcode IDEPackageSupportDisableManifestSandbox -bool YES`。**不要用 scheme 方式做真机构建**（会静默跳过 App 目标，BUILD SUCCEEDED 但装的是旧包）。

**验证边界**：

- 相机相关的验收必须在真机上做，模拟器恒走「无可用摄像头」分支。
- 下列网络服务的国内可达性未实测：Open-Meteo（天气）、OpenStreetMap（地图瓦片）、校时用的 Apple / 百度 / 必应。请求失败时对应水印字段留空，不影响拍摄与归档。
