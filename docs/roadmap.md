# 执行计划

> 本文回答「做什么、按什么顺序、怎么验收」。需求见 [`prd.md`](prd.md)，技术方案见 [`architecture.md`](architecture.md)。
>
> 最后更新：2026-12-14（Wave 5 主体落地后）。**状态以代码为准**：本文与代码不符时，改本文而不是改代码。

## 1. 基础功能清单

「基础功能」= PRD 的 P0 全集 + 追加三节（分类归档 / 水印 / 照片导航）中属于核心的部分。

| # | 模块 | 内容 | 验收方式 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 相机 | 自定义 AVFoundation 采集、实时预览、快门、前后置切换、闪光灯、网格线、点击对焦、捏合变焦 | **真机验收**（iPhone 17 Pro 已装并实拍通过；模拟器不提供摄像头） | **完成**：采集／预览／快门／硬件拍照键／九栏目／检查项、前后置切换、闪光灯、网格线、点击对焦、捏合变焦、拍后确认页、手电筒、定时拍照、水平仪、快拍模式、4K／静音（2026-12-15） |
| 2 | 水印 | 模板驱动字段、拍摄后烧录合成、位置/字号/透明度可调 | `swift test` 比对渲染结果像素 | **核心完成**：CoreText 烧录、位置／字号／透明度可调；字段为固定 7 项（时间/工程/地点/位置/栏目/检查项/拍摄人），追加需求的「字段自由选择」未做 |
| 3 | 存储 | 沙盒目录、AES-GCM 文件加密、SwiftData 元数据 | `swift test` 写入并读回 | **完成** |
| 4 | 台账 | 列表、分组（栏目/工程/地点/日期）、关键词搜索、筛选、详情、备注、标签、删除、多选 | `swift test` 查询断言 + 模拟器 UI | **完成**：双视图、分组、筛选、搜索、详情滑动、批量（删除/分享/存相册/**打包 ZIP**/移动/重烧）、备注与标签编辑、回收站、**扫码校验**（2026-12-15） |
| 5 | 归档 | 工程/地点实体、照片移动、审计留痕 | `swift test` 语义断言 | **部分完成**：工程／地点实体与设置界面已做；照片跨工程移动与审计留痕写入未做 |
| 6 | 导出 | 单张图导出、PDF 报告（封面/时间线/页脚） | `swift test` 产出文件并断言页数 | **完成**：PDF 报告 + 单张/批量分享/存相册/打包 ZIP（2026-12-15） |
| 7 | 安全 | Face ID 启动锁 | 模拟器可验（`LAContext`） | **完成**：`LockGate` + `AppLockModel`（`.deviceOwnerAuthentication`，密码兜底；2026-12-15 核对） |
| 8 | 导航 | 照片经纬度一键跳转地图 | 模拟器可验（`maps://` scheme） | **完成**：详情页经 `MapLink` 生成深链跳系统地图 |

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

### Wave 2：加密文件层与缩略图缓存 ✅ 已完成

- `Crypto/`：AES-GCM（`FileCrypto`）、原子写入（`FileStore`）、密钥抽象与 Keychain 实现（`KeyStore` / `KeychainKeyStore`）
- `Export/ThumbnailRenderer`：`Caches/thumbs/` 缩略图缓存
- 验证：`swift test` 往返 + 密文与明文不同 + 缩略图尺寸与路径断言（`CryptoTests` / `FileStoreTests` / `KeychainConformanceTests` / `ThumbnailTests`）

### Wave 3：水印合成引擎 ✅ 已完成

- `Watermark/`：`WatermarkField` / `WatermarkLayout` / `WatermarkRenderer`（CoreText 绘制，位置与透明度可调）
- 验证：`swift test` 渲染后比对关键区域像素，长文本与空字段降级路径覆盖（`WatermarkTests` / `WatermarkFieldTests`）

### Wave 4：PDF 导出与导航 ✅ 已完成

- `Export/`：`PDFReportBuilder`（封面 / 时间线 / 页脚）、`MapLink`（`maps://` 深链）、`ExportFormat`
- 验证：`swift test` 生成 PDF 并断言页数与文本（`PDFReportTests` / `ExportTests` / `MapLinkTests`）

### Wave 5：App 层（相机与 UI）🚧 进行中

- 已完成：XcodeGen 工程（`project.yml`）、`AVFoundation` 取景与快门、九栏目选择条、检查项必填、定位接入水印、硬件拍照键、锁屏快拍扩展（Camera Capture Extension）+ Control Widget / `CameraCaptureIntent`（三处编入）、台账列表与网格双视图、多选批量删除、最近删除回收站（软删除 + `TrashPolicy` 30 天保留）、详情页左右滑动、设置（拍摄人／工程／地点）、PDF 导出面板
- 未完成：Face ID 启动锁、拍后确认页、相机前后置切换/闪光灯/网格线/点击对焦/捏合变焦、台账关键词搜索、备注与标签编辑、照片跨工程移动与审计留痕
- 验证：真机 iPhone 17 Pro 已安装并实拍通过（`ea8f8d7`）；模拟器验 UI 外壳
- 代码签名：**已不再是阻塞**（1 valid identity，见 §4）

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

代码签名（`security find-identity -v -p codesigning`，2026-12-14 实测）：**1 valid identities found** —— `Apple Development: kpgltu99@protonmail.com (T4478WRBWT)`，team `H4FTZZFAAH`（免费个人团队）。

此前 `find-identity -v` 报 0 的根因**不是缺证书**：证书早已进钥匙串，但信任链评估失败（`find-identity -p basic` 显示 `CSSMERR_TP_NOT_TRUSTED`）——系统钥匙串里只有 2013–2023 已过期的 WWDR **G1** 中间证书，而新证书签发者是 **G3**。从 Xcode 内置的 `AppleWWDRCA-2030.cer`（`/Applications/Xcode.app/Contents/SharedFrameworks/DVTFoundation.framework/Versions/A/Resources/`，subject `OU=G3`）导入 login 钥匙串后恢复为 valid。

| 能力 | 可验证 | 依据 |
| --- | --- | --- |
| 纯逻辑（模型/加密/合成/PDF） | 是 | `swift test`，SPM target |
| UI 布局与交互 | 是 | 模拟器 iPhone 17 / 18 Pro / Air 可用 |
| Face ID 流程 | 是 | 模拟器 `LAContext` 可模拟，真机可实测 |
| 相机采集与预览 | **是，真机** | 模拟器不提供摄像头设备 |
| 真机性能指标（冷启动 ≤1.5s、落盘 ≤800ms） | **是，但须 iPhone 13** | 性能基线为 iPhone 13（PRD §3.2），该机当前 `unavailable` |

**签名已不再是阻塞**：真机安装与实拍已在 iPhone 17 Pro 上完成（`ea8f8d7`）。免费个人团队的签名有效期仅 7 天，过期需重装；同一 Apple ID 最多同时装 3 个自签 App——真实的低频摩擦，验收时要记得复位条件。

性能指标以 iPhone 13 为准；在 iPhone 17 Pro 上测得的数据只能作为上限参考，不构成基线验收。

## 5. 待验证项

| 项 | 风险 | 现状（2026-12-14 核对） |
| --- | --- | --- |
| SwiftData 能否直接配置 `NSFileProtectionComplete` | 无公开 API，可能需落到 Core Data 的 key 或自管 store | **已解决**（2026-12-15）：`ModelContainerFactory.applyFileProtection` 对 store 三件套设 `.complete`；真机验证待做 |
| 加密照片是否排除 iCloud 备份 | PRD §4.4 要求，否则加密照片随备份上云 | **已解决**（2026-12-15）：`FileStore.write` 每次写入后重设 `isExcludedFromBackup`；真机验证待做 |
| `CLGeocoder` 离线行为 | 未实测，按「离线失败」设计降级路径 | 已接入 async 逆地理编码（`LocationProvider`）；取不到地址时降级为经纬度文案或「定位不可用」（`CameraScreen.locationText`），**离线本身未实测** |
| 离线地名库的体积与数据许可 | 影响包体积 3~10 MB，数据源许可待查 | 未开始 |
| 「纯本地、全离线」的产品定位是否成立 | 竞品已有工程水印与团队同步，本产品差异仅剩纯本地 | 需真实安全员验证，见 `ui-design.md` §9.5 |
| 九栏目具体命名 | 已按提案实现：`BuiltInCategory` 9 个 case + `CategoryPicker.displayName`（日常巡检／隐患记录／整改前／整改后／班前教育／特种设备／临边洞口／消防动火／文明施工） | **已落地但未经需求方确认**：改名要同步已入库的 `categoryId`，历史记录会失配 |

## 6. 2026-12-15 补充落地（竞品对标批次）

| 项 | 说明 |
| --- | --- |
| 隐私清单 | `Shared/PrivacyInfo.xcprivacy`（不收集数据、不跟踪；UserDefaults CA92.1 + 文件时间戳 C617.1），主 App 与两个扩展共用 |
| 权限文案 | 五条权限补「例如」句式；新增 `NSMotionUsageDescription`（水平仪）；`ITSAppUsesNonExemptEncryption=NO` |
| 水印时间到秒 | 预览（`CameraScreen`）与重烧（`CaptureFieldBuilder`）同步到秒；位置行附 `±Xm` 定位精度（`Capture.locationAccuracy`，轻量迁移） |
| 相机 | 手电筒、前后置切换（低频辅助三件套收进「展开拍摄选项」面板，顶栏只留高频四件——SE 宽度约束） |
| 快拍模式 | 设置开关，快门直接归档跳过确认页（失败有提示）；视频 4K / 录像静音同批 |
| 打包 ZIP | `ZipWriter`（CSCore，store-only 纯 Swift，`unzip -t` 外部通道验证），多选菜单「打包 ZIP」 |
| 扫码校验 | `VerifyView`：扫防伪二维码 → 台账按原图 SHA-256 匹配（`CaptureFieldBuilder`/`CapturePipeline` 的哈希契约闭环） |
| 开屏广告 | 仅接口：`SplashAdProviding` + `SplashAdService`（provider=nil 即零开销直通），未接任何 SDK |
