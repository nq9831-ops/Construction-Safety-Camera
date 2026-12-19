# 开发基线（已拆分，勿在此新增内容）

> ⚠️ **本文已按职责拆分。当前权威版本是下面三份，本文仅作历史留痕与旧引用锚点，内容不再维护：**
>
> - [`prd.md`](prd.md) — 需求原文
> - [`architecture.md`](architecture.md) — 三约束、分层、建模原则、数据模型
> - [`roadmap.md`](roadmap.md) — 基础功能清单、分波、PRD 修正、验证边界、待验证项
>
> 与上述三份冲突时，一律以上述三份为准。
>
> 章节对照：1→`architecture` 1｜2→`architecture` 3｜3→`architecture` 4｜4→`roadmap` 1｜5→`roadmap` 2｜6→`roadmap` 4｜7→`roadmap` 5｜8→`roadmap` 3｜9→`README`

> 以下为拆分前的原始内容，仅作留痕。

## 1. 产品定位（不可妥协的三条）

来自 `README.md:11-13`：

| 约束 | 含义 | 对设计的强制要求 |
| --- | --- | --- |
| 只允许实拍 | 无相册入口，影像只能来自相机现场采集 | 不引入 `PhotosPicker` / `UIImagePickerController`；不声明相册读取权限 |
| 九栏目即拍摄分类 | 归类是拍摄动作的一部分 | 栏目在快门之前选定，随照片一起落库，不留事后整理入口 |
| 全链路离线可用 | 拍摄、归档、哈希、PDF、项目包在无网络下完整可用 | 任何字段都不得依赖网络才可写入；网络只做增强 |

## 2. 核心建模原则：水印是快照，台账是索引

派生自「水印烧录进像素不可逆」× 「地址可修正、照片可移动」。

- **烧录字段**（不可改，代表拍摄瞬间的事实）：时间、经纬度、工程名、地点名、栏目/检查项、拍摄人
- **元数据字段**（可改，代表组织方式）：当前归档工程/地点、详细地址、备注、标签
- 照片变更归档时，像素不变，台账同时展示「拍摄时归属」与「当前归档」，变更写入审计日志

这条原则化解了「分类归档可移动」与「取证可信」的冲突：移动不改写历史，只改变索引。

## 3. 数据模型

```mermaid
erDiagram
    PROJECT ||--o{ SITE : "包含施工地点"
    PROJECT ||--o{ CAPTURE : "归档归属(可变)"
    SITE ||--o{ CAPTURE : "拍摄点位(可变)"
    CATEGORY ||--o{ TEMPLATE : "栏目下的水印预设"
    CATEGORY ||--o{ CAPTURE : "拍摄时选择的栏目"
    TEMPLATE ||--o{ WATERMARK_RULE : "字段与布局"
    TEMPLATE ||--o{ CAPTURE : "套用的水印模板"
    CAPTURE ||--o{ PHOTO : "全景/特写/前后对比"
    CAPTURE }o--o{ TAG : "多对多打标"
    PHOTO ||--o{ FILE_ASSET : "原图/水印图/缩略图"
    CAPTURE ||--o{ AUDIT_LOG : "归档变更留痕"

    PROJECT {
        string id PK
        string name
        date createdAt
    }

    SITE {
        string id PK
        string projectId FK
        string name
        double lat
        double lng
    }

    CATEGORY {
        string id PK
        string name
        int sortOrder
    }

    TEMPLATE {
        string id PK
        string categoryId FK
        string name
        string fieldsJSON
        string layoutJSON
        bool isBuiltIn
    }

    WATERMARK_RULE {
        string id PK
        string templateId FK
        string fieldKey
        string source "system|gps|user_profile|user_input|weather"
        bool required
        int sortOrder
    }

    CAPTURE {
        string id PK
        string projectId FK "当前归档工程(可变)"
        string siteId FK "当前归档地点(可变)"
        string categoryId FK
        string templateId FK
        string itemName
        string projectNameSnapshot "拍摄时工程名(烧录水印)"
        string siteNameSnapshot "拍摄时地点名(烧录水印)"
        date capturedAt
        double lat
        double lng
        string addressCache "地址,可修正"
        string note
    }

    PHOTO {
        string id PK
        string captureId FK
        string role "cover|detail|before|after"
        string originalPath
        string watermarkedPath
        string originalHash "SHA-256 of encoded bytes"
        string thumbPath
    }

    FILE_ASSET {
        string id PK
        string photoId FK
        string kind "original|watermarked|thumb"
        string relPath
        bool encrypted
        int byteSize
    }

    TAG {
        string id PK
        string name
        string colorHex
    }

    AUDIT_LOG {
        string id PK
        string captureId FK
        string action "move|edit|delete"
        string fromValue
        string toValue
        date at
    }
```

字段级定义见实现代码 `Sources/CSCore/Models/`。

## 4. 基础功能清单（本阶段目标：全部落地）

「基础功能」= PRD 的 P0 全集 + 追加三节（分类归档 / 水印 / 照片导航）中属于核心的部分。

| # | 模块 | 内容 | 验收方式 |
| --- | --- | --- | --- |
| 1 | 相机 | 自定义 AVFoundation 采集、实时预览、快门、前后置切换、闪光灯、网格线、点击对焦、捏合变焦 | **真机验收**（iPhone 17 Pro 已就绪；模拟器不提供摄像头）；签名前置见第 6 节 |
| 2 | 水印 | 模板驱动字段、拍摄后烧录合成、位置/字号/透明度可调 | `swift test` 比对渲染结果像素 |
| 3 | 存储 | 沙盒目录、AES-GCM 文件加密、SwiftData 元数据 | `swift test` 写入并读回 |
| 4 | 台账 | 列表、分组（栏目/工程/地点/日期）、关键词搜索、筛选、详情、备注、标签、删除、多选 | `swift test` 查询断言 + 模拟器 UI |
| 5 | 归档 | 工程/地点实体、照片移动、审计留痕 | `swift test` 语义断言 |
| 6 | 导出 | 单张图导出、PDF 报告（封面/时间线/页脚） | `swift test` 产出文件并断言页数 |
| 7 | 安全 | Face ID 启动锁 | 模拟器可验（`LAContext`） |
| 8 | 导航 | 照片经纬度一键跳转地图 | 模拟器可验（`maps://` scheme） |

明确**不在本阶段**：iCloud 同步、离线地名库、天气自动获取、哈希校验页、组织架构与工单。

字段**不缺失**但**值降级**的部分（满足「功能都要」又不违反离线约束）：

- 地址：在线时逆地理编码并缓存；离线显示经纬度，地址标注「待解析」，可手填修正
- 天气：字段保留，值取当日缓存或手选一次，不做自动联网拉取

## 5. 开发分波

按「可验证性」排序，越靠前越能卡死质量。每波独立可交付。

### Wave 1：模型与存储内核

- `Package.swift`（SPM，iOS 17 / macOS 14）
- `Sources/CSCore/Models/`：Project / Site / Category / Template / Capture / Photo / Tag / AuditLog / FileAsset
- `Tests/CSCoreTests/`：关系、级联删除、快照字段与归档字段可分离
- 验证：`swift test`

### Wave 2：加密文件层与缩略图缓存

- AES-GCM 加解密、Keychain 密钥、`Documents/Photos/{original,watermarked}`、`Library/Caches/thumbs/`
- 验证：`swift test` 往返 + 密文与明文不同 + 缩略图可系统回收

### Wave 3：水印合成引擎

- `UIGraphicsImageRenderer` / Core Graphics 绘制、模板字段渲染、位置与透明度
- 验证：`swift test` 渲染后比对关键区域像素，字体缺失等降级路径也覆盖

### Wave 4：PDF 导出与导航

- 封面 / 时间线 / 页脚、按 `Photo.role` 排版、`maps://` 深链生成
- 验证：`swift test` 生成 PDF 并断言页数与文本

### Wave 5：App 层（相机与 UI）

- Xcode 工程、`AVCaptureSession`、SwiftUI 界面、Face ID 锁
- 验证：模拟器验 UI 外壳，**相机部分在真机验收**（真机已就绪，见第 6 节）

## 6. 验证边界（诚实声明）

真机实测（`xcrun devicectl list devices` / `xcrun xctrace list devices`）：

| 设备 | 状态 |
| --- | --- |
| iPhone 17 Pro（`00008150-001E15A40133C01C`） | `available (paired)`，`bootState: booted`，可部署目标 |
| iPhone 13（`00008110-000869283CA2401E`） | `unavailable`，当前未连接 |

代码签名（`security find-identity -v -p codesigning`）：**0 valid identities found**；`~/Library/MobileDevice/Provisioning Profiles/` 为空。

| 能力 | 可验证 | 依据 |
| --- | --- | --- |
| 纯逻辑（模型/加密/合成/PDF） | 是 | `swift test`，SPM target |
| UI 布局与交互 | 是 | 模拟器 iPhone 17 / 18 Pro / Air 可用 |
| Face ID 流程 | 是 | 模拟器 `LAContext` 可模拟，真机可实测 |
| 相机采集与预览 | **是，真机** | 模拟器不提供摄像头设备；真机 iPhone 17 Pro 已配对开机 |
| 真机性能指标（冷启动 ≤1.5s、落盘 ≤800ms） | **是，但须 iPhone 13** | 性能基线为 iPhone 13（PRD 3.2），该机当前 `unavailable` |

**前置阻塞**：真机部署需要代码签名身份与描述文件，当前两者均缺失。需在 Xcode → Settings → Accounts 登录 Apple ID（免费个人账号即可获得 7 天开发签名），或在工程中启用自动签名管理。签名解决前，Wave 5 的相机验收无法开始。

性能指标（PRD 6.1 / 3.2）以 iPhone 13 为准；在 iPhone 17 Pro 上测得的数据只能作为上限参考，不构成基线验收。

## 7. 待验证项

| 项 | 风险 | 何时解决 |
| --- | --- | --- |
| SwiftData 能否直接配置 `NSFileProtectionComplete` | 无公开 API，可能需落到 Core Data 的 key 或自管 store | Wave 2 |
| `CLGeocoder` 离线行为 | 未实测，按「离线失败」设计降级路径 | Wave 4 |
| 离线地名库的体积与数据许可 | 影响包体积 3~10 MB，数据源许可待查 | 基础功能之后 |
| 哈希对象应为编码后字节而非原始像素 | 术语曾在 PRD 与实现间不一致 | Wave 1 定字段语义时确认 |

## 8. 已知的 PRD 表述修正

| 原表述 | 修正 | 依据 |
| --- | --- | --- |
| 3.3「用户不做逐字段勾选」 vs 追加节「信息自由选择」 | 模板为主，字段来源固定；仅 `user_input` / `weather` 允许拍前输入 | 两条并存会退回通用水印相机 |
| 5.1 流程图把水印合成与入库都放在快门到落盘之间 | 快门只负责原始数据落盘与哈希；合成与入库异步，确认页异步加载 | 与 800ms 目标冲突 |
| 6.1「连续拍摄间隔 ≤1s」 vs 5.1「每张进确认页」 | 连拍模式跳过确认页，备注事后批量补录 | 二者互斥 |
| 4.4 照片与数据库放 `Documents/` | 设 `isExcludedFromBackup`，或迁 `Library/Application Support/` | 避免随 iCloud 备份上传 |

## 9. 相关文档

| 文档 | 内容 |
| --- | --- |
| `docs/README.md` | 文档索引、权威顺序、当前进度 |
| `docs/ui-design.md` | UI 设计系统：原则、视觉 token、五个界面结构、验收判据、落地顺序 |

界面实现前先读 `docs/ui-design.md`；视觉 token 落在 `Sources/CSCore/DesignSystem/Tokens.swift`，正文与实现不得散写数值。

## 10. CI 与真机推送脚本（基础设施补充）

- `.github/workflows/ci.yml`：push/PR 到 `main` 触发，macOS 26 runner 上依次跑 `swift test --disable-sandbox` → 向量冻结校验 → `xcodegen generate` → iOS 模拟器构建（`-destination 'generic/platform=iOS Simulator'`，不依赖具体模拟器型号）。
- `Scripts/check-vectors.sh`：在临时目录重跑 `csc-vectors` 生成器并与 `docs/vectors/` 做语义比对（GCM nonce 随机导致密文字节每次不同，不能直接逐字节 diff；比对文件清单、明文参照、manifest/key.wrap 去随机字段后的内容及冻结样本自洽性）。
- `Scripts/push-device.sh`：真机推送防呆脚本（默认设备 UDID `00008150-001E15A40133C01C`）。检查工作区干净 → 递增 `project.yml` 的 `CURRENT_PROJECT_VERSION`（`--no-bump` 跳过）→ `xcodegen generate` → `-target ConstructionSafetyCamera -sdk iphoneos` 构建 → 校验二进制时间戳 / 关键符号 / `CFBundleVersion` → 安装（默认不启动，`--launch` 才启动；`--build-only` 只构建校验）。本机若遇 Xcode 包清单沙箱错误，执行 `defaults write com.apple.dt.Xcode IDEPackageSupportDisableManifestSandbox -bool YES` 并重启 Xcode。
