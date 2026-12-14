# Construction Safety Camera

面向专职安全员的**施工安全影像日志**。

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

`CSCore` 不依赖 UIKit / SwiftUI / AVFoundation，可直接在 macOS 上跑，当前 95 个测试。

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
│   ├── Models/                # 11 个 SwiftData 实体
│   ├── Crypto/                # AES-GCM、Keychain、原子文件写入
│   ├── Watermark/             # CoreText 水印合成
│   ├── Export/                # PDF、地图深链、缩略图
│   ├── Capture/               # 拍摄流水线
│   ├── Storage/               # ModelContainer 工厂
│   └── DesignSystem/          # 视觉 token
├── App/                       # SwiftUI + AVFoundation（iOS 专属）
│   ├── Camera/                # 采集会话与预览层
│   ├── Screens/               # 界面
│   └── DesignSystem/          # token → SwiftUI 映射
├── Tests/CSCoreTests/
├── docs/                      # 设计文档，见下
└── project.yml                # XcodeGen 工程描述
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

| 模块 | 状态 |
| --- | --- |
| 数据模型 | 11 实体 |
| 加密文件层 | 完成（AES-GCM + Keychain + 原子写入） |
| 水印合成 | 完成（CoreText，含字体缺失回退） |
| PDF / 地图深链 / 缩略图 | 完成 |
| 拍摄流水线 | 完成（含删除链路，可在 `swift test` 覆盖） |
| 相机取景与快门 | 完成，真机实拍验证通过（`ea8f8d7`） |
| 九栏目选择、检查项录入 | 完成 |
| 锁屏快拍扩展 | 完成（Camera Capture Extension + Control Widget / `CameraCaptureIntent`，真机安装通过） |
| 台账界面 | 完成：列表／网格双视图、日期／栏目分组、栏目筛选、多选批量删除、详情左右滑动、最近删除回收站 |
| 设置（拍摄人／工程／地点） | 完成 |
| PDF 导出面板 | 完成 |
| 台账关键词搜索、备注与标签编辑 | 未开始 |
| 照片跨工程移动与审计留痕 | 未开始 |
| 相机前后置切换／闪光灯／网格线／点击对焦／捏合变焦 | 未开始 |
| 拍后确认页 | 未开始 |
| 水印字段自由选择 | 未开始（当前固定 7 项） |
| Face ID 启动锁 | 未开始（仅 `UserProfile.faceIdEnabled` 字段） |
| UI 测试 | 未开始 |
| 可运行测试 | 14 个测试文件、98 个用例，`swift test` 全绿 |

**验证边界**：相机取景与快门产物已在 iPhone 17 Pro 上实拍确认（`ea8f8d7`）；模拟器恒走「无可用摄像头」分支。**未实测**：断网场景下的拍摄与导出、iPhone 13 性能基线（设备未连接）、Face ID（未实现）。
