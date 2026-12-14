# 产品需求文档（PRD）

> **本文是需求原文，不是实现方案。**
>
> - 实现层的技术决策见 [`architecture.md`](architecture.md)
> - 执行计划与验收见 [`roadmap.md`](roadmap.md)
> - PRD 中与实现冲突的表述，已在 `roadmap.md` §3 逐条列出修正结论；**冲突处以修正结论为准，本文保持原貌不改**
>
> 落盘时间：首次实现前。来源：需求方原始文档。

---

## 1. 项目背景与产品定位

### 1.1 问题定义

工地安全员使用通用水印相机时，面临的不是"水印不够多"，而是照片拍完之后整条链路的断裂：

- **证据链断裂**：照片没有与检查项、点位强绑定，事后无法证明"何时、何地、检查了什么"。
- **工作流断裂**：照片散落在系统相册或微信群，与整改记录、台账脱节。
- **工具负累**：工作照片污染个人相册；弱网环境不可用；核心功能被付费墙拦截。
- **留痕异化**：拍照沦为形式，安全员无法用照片自证履职。

### 1.2 产品定位

面向施工现场安全员的 iOS 专用取证相机与本地台账工具。

核心价值主张三句话：

- **拍得专业**：水印与检查项绑定，拍出来的照片自带可追溯的上下文。
- **存得干净**：照片只进 App 沙盒，不进系统相册，工作与生活分离。
- **找得回来**：本地台账按项目、检查项、日期组织，支持检索与 PDF 报告导出。

### 1.3 MVP 边界

| 做 | 不做（预留扩展口） |
| --- | --- |
| 自定义相机 + 实时水印合成 | 组织架构、成员邀请、角色分配 |
| 预设水印模板（5～6 个高频场景） | 工单派发、整改流转、复查销号 |
| 本地台账（分组、标签、搜索、备注） | 防伪签名、哈希上链、C2PA |
| 单张/批量导出、PDF 报告 | AI 安全帽检测 |
| 本地加密存储 + Face ID 锁 | WebDAV / 网盘同步 |
| 可选 iCloud 个人同步（P1） | 管理端 Web、订阅付费 |

### 1.4 与通用水印相机的差异

| 维度 | 通用水印相机 | 本产品 MVP |
| --- | --- | --- |
| 核心单元 | 一张照片 | 一条带检查项上下文的巡检记录 |
| 水印来源 | 用户逐字段勾选 | 模板预设，与检查项绑定 |
| 照片去向 | 系统相册 / 厂商云 | App 沙盒私有目录，不污染相册 |
| 台账组织 | 按时间流水 | 按项目、模板、标签、日期多维组织 |
| 交付物 | 单张图 | 单张图 + PDF 巡检报告 |

## 2. 用户角色与核心场景

### 2.1 角色（MVP 仅一个）

一线安全员：使用 iPhone，执行日常巡查与专项检查，拍照取证，整理台账，导出报告交差。MVP 不区分组织角色，所有功能对单一用户开放。

### 2.2 核心场景

**场景 A：日常巡查拍照。** 安全员打开 App，选择"日常巡检"模板，水印自动带入当前时间、GPS 地址、项目名称（首次设置后复用）、拍摄人。拍摄完成后照片进入本地台账，系统相册无任何新增。

**场景 B：隐患记录。** 选择"隐患记录"模板，拍摄隐患全景与特写各一张，添加备注与标签（如"临边防护""2#楼东侧"）。照片与备注在台账中作为一组关联展示。

**场景 C：整改前后对比。** 使用"整改前/整改后"模板分别拍摄，两张照片在台账中标记为同一组，导出时可并排呈现。

**场景 D：交差导出。** 选中某日或某项目的若干照片，生成 PDF 巡检报告（封面、时间线、照片、备注），通过文件 App、微信或邮件分享。

## 3. 功能规格

### 3.1 功能架构

```
┌─────────────────────────────────────────────┐
│                 iOS App（MVP）                │
│  ┌─────────┐ ┌─────────┐ ┌─────────┐        │
│  │ 相机模块 │ │ 水印引擎 │ │ 台账模块 │        │
│  │ AVFoundation│ │ 模板+合成 │ │ 分组/搜索 │      │
│  └────┬────┘ └────┬────┘ └────┬────┘        │
│       └───────────┴───────────┘             │
│                   │                         │
│         本地存储层（加密）                     │
│    SwiftData / 文件沙盒 / Keychain            │
│                   │                         │
│         导出层（可插拔接口）                    │
│      文件 App / 分享 / PDF 生成               │
└─────────────────────────────────────────────┘
```

### 3.2 相机模块（P0）

技术选型：AVFoundation 自定义采集，不使用 UIImagePickerController 或系统相机。

功能点：

- 实时预览，支持前后置切换、闪光灯/补光、网格线、点击对焦、捏合变焦。
- 快门触发后立即对原始像素数据计算哈希并暂存（为后续防伪预留，MVP 不启用签名）。
- 照片写入 App 沙盒 `Documents/Photos/original/`（原图）与 `Documents/Photos/watermarked/`（水印图），全程不调用 PHPhotoLibrary。
- 拍摄完成后进入预览确认页：可重拍、可填写备注/标签、可保存。

性能要求：

- 冷启动到取景器可见 ≤ 1.5s（iPhone 13 基线）。
- 快门触发到照片落盘 ≤ 800ms。
- 连续拍摄间隔 ≤ 1s。

预留扩展：

- 相机启动入口抽象为 `CameraLaunchCoordinator`，后续接入 LockedCameraCapture 扩展时复用同一套 session 配置。
- 预留 AVCaptureEventInteraction 接入点，MVP 不启用右侧按钮直达。

### 3.3 水印引擎（P0）

设计原则：模板数据驱动，字段与检查项绑定，用户不做逐字段勾选。

模板数据结构（本地 JSON / SwiftData）：

```json
{
  "template_id": "daily_patrol",
  "name": "日常巡检",
  "fields": [
    {"key": "time", "label": "时间", "source": "system", "required": true},
    {"key": "location", "label": "地点", "source": "gps", "required": true},
    {"key": "project", "label": "项目名称", "source": "user_profile", "required": true},
    {"key": "item", "label": "检查项", "source": "user_input", "required": true},
    {"key": "inspector", "label": "拍摄人", "source": "user_profile", "required": true}
  ],
  "layout": {"position": "bottom", "opacity": 0.6, "font_size": 14}
}
```

MVP 模板清单：日常巡检、隐患记录、整改前、整改后、班前教育、特种设备检查。

合成方式：拍摄后合成（非实时叠加），使用 Core Graphics / UIGraphicsImageRenderer 将水印绘制到水印图副本上。原图保持纯净，便于后续防伪签名。

样式能力：水印位置（底部/侧边）、字号、底色透明度可调；MVP 不做自由拖拽与自定义字段组合。

### 3.4 台账模块（P0）

数据组织：

- 主列表按日期倒序，支持切换为按模板、按项目分组。
- 每条记录展示：水印缩略图、时间、模板名、检查项、标签、备注摘要。
- 支持多选、批量删除、批量导出。

检索：

- 关键词搜索（项目名、检查项、备注）。
- 筛选条件：模板类型、日期范围、标签。
- MVP 不做全文检索与复杂组合查询。

详情页：

- 大图查看（原图/水印图切换）。
- 编辑备注与标签。
- 单张导出、分享、删除。

### 3.5 导出模块（P0）

接口设计（可插拔）：

```swift
protocol ExportProvider {
    func export(records: [InspectionRecord], format: ExportFormat) async throws -> URL
}
```

MVP 实现两个 Provider：

- `ImageExportProvider`：导出含水印原图到文件 App 或分享面板。
- `PDFReportProvider`：生成巡检 PDF 报告。

PDF 报告结构：

- 封面：项目名称、报告日期范围、安全员、照片总数。
- 时间线：按时间排列的照片、检查项、备注、标签。
- 页脚：生成时间、App 版本。

分享通道：系统分享面板（微信、邮件、文件 App、AirDrop）。

### 3.6 本地安全（P0）

- 照片文件使用 AES-GCM 加密存储，密钥存 Keychain（`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`）。
- 数据库使用 SwiftData（或 Core Data）并启用文件保护等级 `NSFileProtectionComplete`。
- App 启动支持 Face ID / Touch ID 锁（可选开关）。
- 不采集用户身份信息，不上传任何数据（MVP 无网络请求）。

### 3.7 iCloud 个人同步（P1，MVP 后第一批）

定位：免费、可选的跨设备备份，解决"换机不丢台账"。

技术方案：CloudKit 私有数据库 + 用户 iCloud 配额，不同步原图（原图体积大，走手动导出迁移），仅同步台账元数据、水印图缩略图、模板配置。

约束：

- 默认关闭，用户主动开启。
- 不开启时 App 完全离线可用。
- 同步状态在 UI 上诚实展示（本地已存 / 等待同步 / 已同步），不显示虚假绿勾。

## 4. 技术架构

### 4.1 技术栈

| 层 | 选型 | 说明 |
| --- | --- | --- |
| UI | SwiftUI（主）+ UIKit（相机预览层） | 相机预览用 UIViewRepresentable 包装 AVCaptureVideoPreviewLayer |
| 相机 | AVFoundation | 自定义采集、AVCapturePhotoOutput |
| 水印合成 | Core Graphics / UIGraphicsImageRenderer | 拍摄后合成，原图与水印图分离 |
| 定位 | CoreLocation | 逆地理编码用 CLGeocoder，结果缓存 |
| 存储 | SwiftData + 文件沙盒 | 元数据入库，原图/水印图存文件 |
| 加密 | CryptoKit（AES-GCM）+ Keychain | 文件加密，密钥设备绑定 |
| 导出 | PDFKit / UIGraphicsPDFRenderer | PDF 报告生成 |
| 同步（P1） | CloudKit | 私有数据库，可选开启 |
| 依赖管理 | Swift Package Manager | 不引入重型第三方框架 |

### 4.2 模块划分

```
App/
├── Camera/          # 相机采集、预览、快门
├── Watermark/       # 模板模型、渲染引擎
├── Ledger/          # 台账列表、详情、搜索
├── Export/          # 导出接口与 Provider 实现
├── Storage/         # SwiftData 模型、文件管理、加密
├── Profile/         # 项目名称、拍摄人等用户配置
└── Common/          # 权限、日志、错误处理
```

### 4.3 数据模型

**InspectionRecord（巡检记录）**

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| id | UUID | 主键 |
| templateId | String | 模板标识 |
| itemName | String | 检查项名称 |
| projectName | String | 项目名称（来自用户配置） |
| inspectorName | String | 拍摄人 |
| capturedAt | Date | 拍摄时间（系统时间） |
| latitude / longitude | Double | GPS 坐标 |
| address | String? | 逆地理编码地址 |
| note | String? | 备注 |
| tags | [String] | 标签 |
| originalPath | String | 原图相对路径 |
| watermarkedPath | String | 水印图相对路径 |
| originalHash | String? | 原图 SHA-256（预留） |
| signature | Data? | 设备签名（预留，MVP 空） |
| anchorTxId | String? | 链上锚定 ID（预留，MVP 空） |
| orgId | String? | 组织 ID（预留，MVP 空） |
| createdAt / updatedAt | Date | 审计字段 |

**WatermarkTemplate（水印模板）**

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| id | String | 模板标识 |
| name | String | 模板名称 |
| fieldsJSON | String | 字段配置（见 3.3） |
| layoutJSON | String | 布局配置 |
| isBuiltIn | Bool | 是否内置模板 |

**UserProfile（用户配置）**

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| projectName | String | 默认项目名称 |
| inspectorName | String | 默认拍摄人 |
| faceIdEnabled | Bool | 启动锁开关 |
| icloudSyncEnabled | Bool | iCloud 同步开关（P1） |

### 4.4 照片存储路径

```
Documents/
├── Photos/
│   ├── original/{recordId}.heic      # 原图（加密）
│   └── watermarked/{recordId}.jpg    # 水印图（加密）
├── Exports/                          # 临时导出文件，定期清理
└── default.store                     # SwiftData 数据库
```

清理策略：`Exports/` 目录超过 7 天的文件自动删除；删除记录时同步删除原图与水印图。

### 4.5 权限声明（Info.plist）

- `NSCameraUsageDescription`：用于拍摄安全巡检照片。
- `NSLocationWhenInUseUsageDescription`：用于在照片水印中记录拍摄地点。
- `NSPhotoLibraryAddUsageDescription`：仅在用户主动导出到相册时触发，App 内部拍摄不写入相册。
- `NSFaceIDUsageDescription`：用于 App 启动解锁。

## 5. 关键流程

### 5.1 拍摄流程

```
用户点击拍摄
  → 检查相机/定位权限
  → 展示取景器（水印预览可选）
  → 快门触发
  → AVCapturePhotoOutput 回调原始像素
  → 计算 SHA-256（预留）
  → 写入 original/（加密）
  → 水印合成 → 写入 watermarked/（加密）
  → 写入 InspectionRecord
  → 进入确认页（备注/标签/保存）
```

### 5.2 导出流程

```
用户选择记录
  → 选择导出格式（图片 / PDF）
  → ExportProvider 生成文件到 Exports/
  → 系统分享面板
  → 用户完成分享后清理临时文件
```

### 5.3 删除流程

```
用户删除记录
  → 二次确认
  → 删除 original/ 与 watermarked/ 文件
  → 删除数据库记录
  → 清理关联的导出缓存
```

## 6. 非功能需求

### 6.1 性能

- 冷启动 ≤ 2s（iPhone 13 基线）。
- 相机冷启动到取景器 ≤ 1.5s。
- 台账列表 1000 条记录滚动流畅（缩略图懒加载 + 降采样）。
- PDF 生成 50 张照片 ≤ 5s。

### 6.2 存储

- 单张原图（HEIC）约 2～4MB，水印图（JPEG 质量 0.85）约 1～2MB。
- 提供存储占用统计与"清理缓存"入口。
- 不在 MVP 做自动压缩策略，避免影响取证质量。

### 6.3 隐私与合规

- MVP 无网络请求，无账号体系，不采集个人身份信息。
- 照片中可能包含工人面部，App 内提供"导出前人脸模糊"开关（P1，MVP 可先不做，但需在隐私政策中说明数据仅存本地）。
- 隐私政策明确：数据默认仅存设备本地；用户主动导出或开启 iCloud 同步时，数据离开设备由用户自主控制。

### 6.4 可用性

- 全离线可用，无网络时所有核心功能正常。
- 定位失败时水印显示"定位不可用"，不阻塞拍摄。
- 存储空间不足时给出明确提示，不静默失败。

## 7. 里程碑与排期建议

| 阶段 | 内容 | 建议周期 |
| --- | --- | --- |
| M0 技术验证 | AVFoundation 相机 demo、水印合成、沙盒存储、加密读写 | 1～2 周 |
| M1 核心相机 | 相机模块、模板引擎、拍摄确认页、本地存储 | 3～4 周 |
| M2 台账与导出 | 列表、详情、搜索、标签、图片导出、PDF 报告 | 3～4 周 |
| M3 打磨与上架 | Face ID 锁、性能优化、隐私政策、App Store 素材与审核 | 2～3 周 |
| M4（后续） | iCloud 同步、右侧按钮扩展、组织架构与工单 | 另立版本 |

MVP 总周期估算：9～13 周（单人开发，不含审核等待）。

## 8. 风险与应对

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| 定位在工地环境漂移大 | 水印地址不准 | 显示经纬度 + 地址，地址可手动修正；MVP 不做围栏 |
| 水印合成性能不足 | 拍摄体验卡顿 | 合成放后台队列，确认页异步加载水印图 |
| App Store 审核对"相机+定位"敏感 | 上架延误 | 权限说明写清楚用途，审核备注中说明无网络请求、数据仅本地 |
| 用户不填项目名称 | 水印字段缺失 | 首次启动引导填写，拍摄前若为空则提示 |
| 后续加工单/组织时数据模型不兼容 | 迁移成本高 | 已预留 orgId、hash、signature、anchorTxId 字段 |
| iCloud 同步状态不可控 | 用户误解数据已备份 | UI 诚实展示同步状态，提供手动导出备份作为兜底 |

## 9. 后续版本预留设计

以下能力不在 MVP 实现，但架构上已留口：

- **防伪链**：原图 SHA-256 + Secure Enclave 签名 + 可信时间戳；`originalHash`、`signature` 字段已预留。
- **区块链锚定**：`anchorTxId` 字段已预留，异步锚定，不阻塞拍摄。
- **组织架构与工单**：`orgId` 字段已预留；组织数据走独立服务端同步，不与 iCloud 个人同步混用。
- **右侧相机控制按钮**：LockedCameraCapture 扩展，复用 `CameraLaunchCoordinator`。
- **AI 安全帽检测**：端侧 Core ML，拍摄后异步提示，不阻塞快门。
- **WebDAV / 网盘同步**：实现新的 `ExportProvider` 或独立同步模块，不改动核心存储层。

## 10. 附录：MVP 验收清单

- [ ] 拍摄照片后，系统相册无新增。
- [ ] 水印包含时间、地点、项目、检查项、拍摄人。
- [ ] 断网状态下可正常拍摄、查看、导出。
- [ ] 删除记录后，原图与水印图文件同步删除。
- [ ] 台账支持按模板、日期、标签筛选。
- [ ] PDF 报告可正常生成并分享。
- [ ] Face ID 锁开启后，冷启动需验证。
- [ ] 数据库与照片文件均为加密存储。
- [ ] App 无任何网络请求（MVP 验收时可抓包确认）。
- [ ] 隐私政策在 App 内可访问。

---

## 附：追加需求（后续补充，与上文同等效力）

### 分类归档

创建工程及施工地点，分类归档管理照片，照片可在工程及施工地点中移动。

### 水印

天气、经纬度、施工地点、工程名称、拍摄时间、备注等信息自由选择。

### 照片导航

照片记录了经纬度地理信息，打开照片，可以一键导航至照片的施工地点。
