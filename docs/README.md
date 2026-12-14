# 文档索引

本目录是项目的全部设计输入。代码回答「怎么写的」，这里回答「为什么这么写」。

## 文档地图

| 文档 | 回答的问题 | 什么时候改 |
| --- | --- | --- |
| [`prd.md`](prd.md) | **要做什么**——需求原文：问题定义、场景、功能规格、非功能需求、风险、验收清单 | 需求变更时由需求方修订；**实现层的修正不写在这里** |
| [`architecture.md`](architecture.md) | **系统长什么样**——三条不可妥协约束、分层与依赖方向、核心建模原则、数据模型与字段语义 | 数据结构或模块边界变化时 |
| [`roadmap.md`](roadmap.md) | **按什么顺序做、怎么验收**——基础功能清单、Wave 1~5 分波、PRD 表述修正、验证边界、待验证项 | 计划推进或验证结论变化时 |
| [`ui-design.md`](ui-design.md) | **界面怎么做**——设计原则、视觉 token、五个界面线框、验收判据、竞品实测结论 | 界面方案变化时 |
| [`apple-resources.md`](apple-resources.md) | **遵守哪些 Apple 规范**——官方硬性约束、相关示例代码索引、设计与字体资源、落到代码层的约定 | 引入新系统能力时 |

## 权威顺序

**代码 > 文档 > 对话中的口头结论。**

代码与文档冲突时以代码为准，并回头修文档——不允许只改一头。

PRD 与实现冲突时，以 `roadmap.md` §3 的「已知的 PRD 表述修正」为准；`prd.md` 保持原文不改，作为需求留痕。

## 当前状态

| 项 | 状态 |
| --- | --- |
| 需求 | 已落盘（`prd.md`，含追加的分类归档 / 水印 / 照片导航三节） |
| 数据模型 | 10 实体已实现：Project / Site / Category / Template / WatermarkRule / Capture / Photo / FileAsset / Tag / AuditLog |
| 加密文件层 | 未开始 |
| 水印合成 | 未开始 |
| PDF 导出 | 未开始 |
| UI 与相机 | 未开始；`Tokens.swift` 不存在，无一行 SwiftUI |
| 可运行测试 | 7 个（数据模型语义 3 + 关系级联 4），`swift test` 全绿 |
| 真机 | iPhone 17 Pro 已配对开机；**代码签名缺失，装不上 App** |
| 推送 | 全部提交已推送至 `origin/main` |

## 仓库结构

```
Construction-Safety-Camera Public/
├── Package.swift              # SPM：CSCore 逻辑层（可在 macOS 上 swift test）
├── Sources/CSCore/
│   ├── Models/                # SwiftData 实体，10 个
│   └── DesignSystem/          # 视觉 token 与组件（待建）
├── Tests/CSCoreTests/         # 7 个测试，无 UIKit 依赖
├── docs/                      # 本目录
└── App/                       # Xcode App 工程（待建，Wave 5）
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
