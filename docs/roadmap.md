# 执行计划

> 本文回答「做什么、按什么顺序、怎么验收」。需求见 [`prd.md`](prd.md)，技术方案见 [`architecture.md`](architecture.md)。
>
> 最后更新：Wave 1 完成后。

## 1. 基础功能清单

「基础功能」= PRD 的 P0 全集 + 追加三节（分类归档 / 水印 / 照片导航）中属于核心的部分。

| # | 模块 | 内容 | 验收方式 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 相机 | 自定义 AVFoundation 采集、实时预览、快门、前后置切换、闪光灯、网格线、点击对焦、捏合变焦 | **真机验收**（iPhone 17 Pro 已就绪；模拟器不提供摄像头） | 未开始 |
| 2 | 水印 | 模板驱动字段、拍摄后烧录合成、位置/字号/透明度可调 | `swift test` 比对渲染结果像素 | 未开始 |
| 3 | 存储 | 沙盒目录、AES-GCM 文件加密、SwiftData 元数据 | `swift test` 写入并读回 | 未开始 |
| 4 | 台账 | 列表、分组（栏目/工程/地点/日期）、关键词搜索、筛选、详情、备注、标签、删除、多选 | `swift test` 查询断言 + 模拟器 UI | 未开始 |
| 5 | 归档 | 工程/地点实体、照片移动、审计留痕 | `swift test` 语义断言 | 数据层完成，服务层未开始 |
| 6 | 导出 | 单张图导出、PDF 报告（封面/时间线/页脚） | `swift test` 产出文件并断言页数 | 未开始 |
| 7 | 安全 | Face ID 启动锁 | 模拟器可验（`LAContext`） | 未开始 |
| 8 | 导航 | 照片经纬度一键跳转地图 | 模拟器可验（`maps://` scheme） | 未开始 |

**明确不在本阶段**：iCloud 同步、离线地名库、天气自动获取、哈希校验页、组织架构与工单。

字段**不缺失**但**值降级**的部分（满足「功能都要」又不违反离线约束）：

- 地址：在线时逆地理编码并缓存；离线显示经纬度，地址标注「待解析」，可手填修正
- 天气：字段保留，值取当日缓存或手选一次，不做自动联网拉取

## 2. 开发分波

按「可验证性」排序，越靠前越能卡住质量。每波独立可交付。

### Wave 1：模型与存储内核 ✅ 已完成

- `Package.swift`（SPM，iOS 17 / macOS 14）
- `Sources/CSCore/Models/`：Project / Site / Category / Template / WatermarkRule / Capture / Photo / FileAsset / Tag / AuditLog，共 10 实体
- `Tests/CSCoreTests/`：7 个语义测试
- 验证：`swift test` → 7 passed / 0 failures；多对多测试做过变异对照（清空标签 → 2 failures → 恢复 → 7 passed）

### Wave 2：加密文件层与缩略图缓存

- AES-GCM 加解密、Keychain 密钥、`Documents/Photos/{original,watermarked}`、`Library/Caches/thumbs/`
- 验证：`swift test` 往返 + 密文与明文不同 + 缩略图可系统回收
- 状态：未开始

### Wave 3：水印合成引擎

- `UIGraphicsImageRenderer` / Core Graphics 绘制、模板字段渲染、位置与透明度
- 验证：`swift test` 渲染后比对关键区域像素，字体缺失等降级路径也覆盖
- 状态：未开始

### Wave 4：PDF 导出与导航

- 封面 / 时间线 / 页脚、按 `Photo.role` 排版、`maps://` 深链生成
- 验证：`swift test` 生成 PDF 并断言页数与文本
- 状态：未开始

### Wave 5：App 层（相机与 UI）

- Xcode 工程、`AVCaptureSession`、SwiftUI 界面、Face ID 锁
- 验证：模拟器验 UI 外壳，**相机部分在真机验收**
- 状态：未开始；**前置阻塞：代码签名缺失**

## 3. 已知的 PRD 表述修正

PRD 原文（[`prd.md`](prd.md)）保持原貌不改，冲突处以本表为准：

| PRD 原表述 | 修正 | 依据 |
| --- | --- | --- |
| §3.3「用户不做逐字段勾选」 vs 追加节「信息自由选择」 | 模板为主，字段来源固定；仅 `user_input` / `weather` 允许拍前输入 | 两条并存会退回通用水印相机 |
| §5.1 流程图把水印合成与入库都放在快门到落盘之间 | 快门只负责原始数据落盘与哈希；合成与入库异步，确认页异步加载 | 与 §3.2 的 800ms 目标冲突 |
| §6.1「连续拍摄间隔 ≤1s」 vs §5.1「每张进确认页」 | 连拍模式跳过确认页，备注事后批量补录 | 二者互斥，需明确交互模型 |
| §4.4 照片与数据库放 `Documents/` | 设 `isExcludedFromBackup`，或迁 `Library/Application Support/` | 避免随 iCloud 备份上传加密照片 |
| §4.5 声明 `NSPhotoLibraryAddUsageDescription` | 若不做「存到相册」功能则应删除；若保留则须补对应 Provider | MVP 明确不写相册（§3.2、§10），当前声明多余 |
| §4.3 `InspectionRecord` 单照片、`projectName` 为字符串 | 改为 `Capture` 1:N `Photo` + `Project`/`Site` 实体 | 场景 B/C 与追加需求「分类归档」装不下，详见 `architecture.md` §4.1 |

## 4. 验证边界（实测）

真机实测（`xcrun devicectl list devices` / `xcrun xctrace list devices`）：

| 设备 | 状态 |
| --- | --- |
| iPhone 17 Pro（`00008150-001E15A40133C01C`） | `available (paired)`，`bootState: booted` |
| iPhone 13（`00008110-000869283CA2401E`） | `unavailable`，当前未连接 |

代码签名（`security find-identity -v -p codesigning`）：**0 valid identities found**；`~/Library/MobileDevice` 目录不存在（从未配置过开发者账号）。

| 能力 | 可验证 | 依据 |
| --- | --- | --- |
| 纯逻辑（模型/加密/合成/PDF） | 是 | `swift test`，SPM target |
| UI 布局与交互 | 是 | 模拟器 iPhone 17 / 18 Pro / Air 可用 |
| Face ID 流程 | 是 | 模拟器 `LAContext` 可模拟，真机可实测 |
| 相机采集与预览 | **是，真机** | 模拟器不提供摄像头设备 |
| 真机性能指标（冷启动 ≤1.5s、落盘 ≤800ms） | **是，但须 iPhone 13** | 性能基线为 iPhone 13（PRD §3.2），该机当前 `unavailable` |

**前置阻塞**：真机部署需要代码签名身份与描述文件，当前两者均缺失。需在 Xcode → Settings → Accounts 登录 Apple ID（免费个人账号可获得开发签名），或在工程中启用自动签名管理。签名解决前，Wave 5 的相机验收无法开始。

性能指标以 iPhone 13 为准；在 iPhone 17 Pro 上测得的数据只能作为上限参考，不构成基线验收。

## 5. 待验证项

| 项 | 风险 | 何时解决 |
| --- | --- | --- |
| SwiftData 能否直接配置 `NSFileProtectionComplete` | 无公开 API，可能需落到 Core Data 的 key 或自管 store | Wave 2 |
| `CLGeocoder` 离线行为 | 未实测，按「离线失败」设计降级路径 | Wave 4 |
| 离线地名库的体积与数据许可 | 影响包体积 3~10 MB，数据源许可待查 | 基础功能之后 |
| 「纯本地、全离线」的产品定位是否成立 | 竞品已有工程水印与团队同步，本产品差异仅剩纯本地 | 需真实安全员验证，见 `ui-design.md` §9.5 |
| 九栏目具体命名 | 当前为提案（日常巡检/隐患/整改前/整改后/班前教育/特种设备/临边防护/消防动火/文明施工），未经需求方确认 | 开工 Wave 5 前 |
