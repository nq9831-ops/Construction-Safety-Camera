# 技术架构

> 本文回答「系统长什么样、为什么这样分层、数据怎么组织」。
> 需求原文见 [`prd.md`](prd.md)；执行计划与验收见 [`roadmap.md`](roadmap.md)；界面方案见 [`ui-design.md`](ui-design.md)。
>
> 状态：数据模型 11 实体、加密文件层、水印引擎、导出层、拍摄流水线均已实现并进测试；App 层进行中。最后核对代码：`Sources/CSCore/`、`App/`。

## 1. 不可妥协的三条约束

来自 `README.md:11-13`，任何设计决策都不得违反：

| 约束 | 含义 | 对设计的强制要求 |
| --- | --- | --- |
| 只允许实拍 | 无相册入口，影像只能来自相机现场采集 | 不引入 `PhotosPicker` / `UIImagePickerController`；不声明相册读取权限 |
| 九栏目即拍摄分类 | 归类是拍摄动作的一部分 | 栏目在快门之前选定，随照片一起落库，不留事后整理入口 |
| 全链路离线可用 | 拍摄、归档、哈希、PDF、项目包在无网络下完整可用 | 任何字段都不得依赖网络才可写入；网络只做增强 |

## 2. 分层与模块边界

```mermaid
flowchart TB
    subgraph App["App 层（Wave 5，进行中）"]
        UI["SwiftUI 界面"]
        CAM["AVFoundation 相机"]
        EXT["锁屏快拍扩展<br/>Camera Capture Extension"]
    end

    subgraph Core["CSCore 逻辑层（SPM，可本机验证）"]
        MODELS["Models<br/>11 个 SwiftData 实体"]
        CRYPTO["Crypto<br/>AES-GCM 文件加密"]
        WATERMARK["Watermark<br/>CoreText 合成引擎"]
        EXPORT["Export<br/>PDF / 地图深链 / 缩略图"]
        CAPTURE["Capture<br/>拍摄流水线与删除链路"]
        DESIGN["DesignSystem<br/>视觉 token"]
    end

    subgraph Store["存储"]
        SD["SwiftData 元数据"]
        FS["沙盒文件"]
        KC["Keychain 密钥"]
    end

    App --> Core
    MODELS --> SD
    CRYPTO --> FS
    CRYPTO --> KC
```

**为什么把逻辑层拆成独立 SPM 包**：`CSCore` 不依赖 UIKit / SwiftUI / AVFoundation，因此能在 macOS 上直接 `swift test`，不必每次走模拟器。当前 98 个测试全部这样跑，反馈周期从「分钟级」降到「秒级」。相机是真机专属能力，被隔离在 App 层——这让绝大部分代码在没有真机的情况下依然可验证。

依赖方向铁律：**App → Core，绝不反向**。`CSCore` 内不得出现 `import UIKit`。

## 3. 核心建模原则：水印是快照，台账是索引

派生自两个事实的乘积：「水印烧录进像素不可逆」× 「地址可修正、照片可移动」。

- **烧录字段**（不可改，代表拍摄瞬间的事实）：时间、经纬度、工程名、地点名、栏目/检查项、拍摄人
- **元数据字段**（可改，代表组织方式）：当前归档工程/地点、详细地址、备注、标签
- 照片变更归档时，像素不变，台账同时展示「拍摄时归属」与「当前归档」，变更写入审计日志

这条原则化解了「分类归档可移动」与「取证可信」的冲突：移动不改写历史，只改变索引。代码落点：`Capture.projectNameSnapshot`（烧录）与 `Capture.projectId`（可变）并存；`AuditLog` 记录变更前后值。

## 4. 数据模型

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
        string field
        string fromValue
        string toValue
        date at
    }
```

源码：`Sources/CSCore/Models/`，一个实体一个文件。

### 4.1 与 PRD 数据模型的差异及理由

PRD §4.3 的 `InspectionRecord` 是一个扁平结构，实现层做了三处实质改动：

| 改动 | PRD 原设计 | 实现 | 理由 |
| --- | --- | --- | --- |
| 记录与照片拆分 | 一条 `InspectionRecord` 只有一组 `originalPath` / `watermarkedPath` | `Capture` 1 : N `Photo` | 场景 B 要「全景+特写各一张作为一组」、场景 C 要「整改前后标记为同一组」，单照片模型装不下 |
| 工程/地点实体化 | `projectName: String` 来自 `UserProfile` 单值 | `Project` / `Site` 独立实体 + `Capture.projectId` / `siteId` | 追加需求要求「创建工程及施工地点，照片可在其中移动」，单值字符串无法承载多工程与移动 |
| 引入 `AuditLog` | 无 | 独立实体 | 移动归档若不留下变更记录，照片上写着工地 A、台账归在工地 B 时将无法追溯 |
| `originalHash` 提前启用 | 标注「预留，MVP 空」 | 拍摄即计算并落库 | 哈希只在拍摄瞬间对编码后字节计算才有证明力，事后补算无意义；成本约等于零 |

## 5. 字段的两个语义群（不可混淆）

`Capture` 上有两组字段，名字相近但职责对立，改动时必须分清：

| 群 | 字段 | 可改性 | 谁写 |
| --- | --- | --- | --- |
| 快照（烧录进像素） | `projectNameSnapshot`、`siteNameSnapshot`、`capturedAt`、`lat`、`lng`、`categoryId`、`itemName` | **永不修改** | 拍摄流程 |
| 索引（台账组织） | `projectId`、`siteId`、`addressCache`、`note` | 可修改 | 台账编辑与归档操作，每次变更写 `AuditLog` |

对应测试：`Tests/CSCoreTests/DataModelTests.swift` 的 `testArchivingMoveDoesNotRewriteSnapshotFields`。

## 6. 尚未确定的架构问题

| 问题 | 状态 | 后续动作 |
| --- | --- | --- |
| SwiftData 能否直接配置 `NSFileProtectionComplete` | **仍未解决**：全库 `grep FileProtection` 无命中，数据库文件保护等级未设 | 落到 Core Data 的 `NSPersistentStoreFileProtectionKey` 或自管 store |
| 加密照片与 1000 条滚动的性能冲突 | 缩略图独立缓存层（`Caches/thumbs/`）**已实现**（`ThumbnailRenderer`），但 1000 条滚动未实测 | 待真实数据量验收 |
| 加密照片是否排除 iCloud 备份 | **仍未做**：`grep isExcludedFromBackup` 无命中 | 按 PRD §4.4 补设 |
| 离线地名库的体积与许可 | 未开始 | 基础功能之后 |
