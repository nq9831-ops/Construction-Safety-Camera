# 文档索引

本目录是项目的全部设计输入。代码回答「怎么写的」，这里回答「为什么这么写」。

## 文档地图

| 文档 | 回答的问题 | 什么时候改 |
| --- | --- | --- |
| [`prd.md`](prd.md) | **要做什么**——需求原文：问题定义、场景、功能规格、非功能需求、风险、验收清单 | 需求变更时由需求方修订；**实现层的修正不写在这里** |
| [`architecture.md`](architecture.md) | **系统长什么样**——三条不可妥协约束、分层与依赖方向、核心建模原则、数据模型与字段语义 | 数据结构或模块边界变化时 |
| [`roadmap.md`](roadmap.md) | **按什么顺序做、怎么验收**——现状基线、调研事实基础（竞品+法规日历）、迭代总案批次 A–I、里程碑、PRD 表述修正、验证边界 | 计划推进或验证结论变化时 |
| [`backup-format-spec-v1.md`](backup-format-spec-v1.md) | **跨平台怎么对接**——备份/交接包格式规范：目录布局、加密信封、manifest/库快照 JSON schema、哈希校验、恢复语义；面向 macOS 管理端、Windows 验真器、Android/鸿蒙拍摄端的格式层实现者 | 备份包结构、加密参数或 DTO 字段变化时；测试向量见 `docs/vectors/` |
| [`ui-design.md`](ui-design.md) | **界面怎么做**——设计原则、视觉 token、五个界面线框、验收判据、竞品实测结论 | 界面方案变化时 |
| [`apple-resources.md`](apple-resources.md) | **遵守哪些 Apple 规范**——官方硬性约束、相关示例代码索引、设计与字体资源、落到代码层的约定 | 引入新系统能力时 |

## 权威顺序

**代码 > 文档 > 对话中的口头结论。**

代码与文档冲突时以代码为准，并回头修文档——不允许只改一头。

PRD 与实现冲突时，以 `roadmap.md` §6 的「已知的 PRD 表述修正」为准；`prd.md` 保持原文不改，作为需求留痕。

## 当前状态

> 2026-12-19 按代码核对。细节见 `roadmap.md` §1；数量与完成度以代码为准。

| 项 | 状态 |
| --- | --- |
| 需求 | 已落盘（`prd.md`）；迭代总案 v2 已入 `roadmap.md`（批次 A–I + 法规死线） |
| 数据模型 | 12 实体（新增 `ChecklistItem` 内置检查项）；云备份内核完成 |
| 加密文件层 | 完成（AES-GCM + Keychain + 原子写入 + FileProtection `.complete`） |
| 水印合成 | 完成（CoreText 同源所见即所得、字段自由选、模板库、状态大字、防伪二维码、重烧） |
| 导出 | 完成（PDF / ZIP / 地图深链 / 缩略图 / 扫码校验） |
| UI 与相机 | 完成：前端七屏整体重写（相机全能力 / 图库 / 详情 / 设置）、锁屏快拍三 target、Face ID |
| 可运行测试 | `swift test` 297 用例全绿；AppTests 9 个（模拟器） |
| 真机 | iPhone 17 Pro 已安装并实拍通过；免费签名 **2026-12-21 到期需续签** |
| 推送 | 全部提交已推送至 `origin/main`（`8304a93`） |

## 仓库结构

```
Construction-Safety-Camera Public/
├── Package.swift              # SPM：CSCore 逻辑层（可在 macOS 上 swift test）
├── Sources/CSCore/            # 模型、加密、水印、导出、拍摄流水线、视觉 token
├── App/                       # SwiftUI + AVFoundation（iOS 专属）
├── Extension/                 # 锁屏快拍扩展（Camera Capture Extension）
├── Tests/CSCoreTests/         # 14 个测试文件，无 UIKit 依赖
├── docs/                      # 本目录
└── project.yml                # XcodeGen 工程描述（.xcodeproj 不入库）
```

逻辑层与界面层分离的用意：`CSCore` 不依赖 UIKit / SwiftUI / AVFoundation，可在 macOS 上用 `swift test` 验证，不必每次走模拟器。依赖方向铁律是 **App → Core，绝不反向**。

## 开发规范（硬约束）

1. **以 Apple 官方文档与示例代码为准**。涉及系统框架的行为，先查 `docs/apple-resources.md` 与其中的原始数据（`docs/apple/`），不凭记忆断言。
2. **不编造 API**。签名拿不准时读本地 SDK 头文件或 `.swiftinterface`，读不到就写明未实现的原因，不写"看起来对"的代码。
3. **不捆绑第三方**。引入依赖前必须论证；当前运行时零第三方依赖。
4. **界面用系统组件**：SF Symbols、系统字体、语义色；不自造手势。
5. 抓取外部资料失败时如实标注障碍（如代理阻断），不把推断写成结论。

## 文档维护规则

1. 新增设计决策时，先判断它属于「要做什么」「系统长什么样」「按什么顺序做」还是「界面怎么做」，写进对应文档，不要另起一份。
2. 任何文档里的数值若来自外部标准（Apple HIG / WCAG），必须标注来源；项目自定的阈值也要标明是自定，不得混称「标准」。
3. 未经实测的判断标注「待验证」，不要写成结论。
