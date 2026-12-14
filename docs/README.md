# 文档索引

本目录是项目的全部设计输入。代码回答「怎么写的」，这里回答「为什么这么写」。

## 读哪一份

| 文档 | 回答的问题 | 谁维护 |
| --- | --- | --- |
| [`development-baseline.md`](development-baseline.md) | 产品定位、三条不可妥协约束、数据模型、基础功能清单、开发分波、验证边界、待验证项 | 架构与实现决策变更时更新 |
| [`ui-design.md`](ui-design.md) | 没有设计师时 UI 怎么做：设计原则、视觉 token、五个界面结构、验收判据 | 界面方案变更时更新 |

上游需求（PRD）来自对话，尚未落成独立文件。PRD 中的表述冲突已在 `development-baseline.md` §8 逐条修正，**以修正后的表述为准**。

## 权威顺序

代码 > 本文档 > 对话中的口头结论。

当代码与文档冲突时，以代码为准，并回头修文档——不允许只改一头。

## 当前状态

| 项 | 状态 |
| --- | --- |
| 数据模型 | 10 实体已实现：Project / Site / Category / Template / WatermarkRule / Capture / Photo / FileAsset / Tag / AuditLog |
| 加密文件层 | 未开始 |
| 水印合成 | 未开始 |
| PDF 导出 | 未开始 |
| UI 与相机 | 未开始；真机 iPhone 17 Pro 已就绪，代码签名缺失（阻塞真机部署） |
| 可运行测试 | 7 个（数据模型语义 3 + 关系级联 4） |

## 仓库结构

```
Construction-Safety-Camera Public/
├── Package.swift              # SPM：CSCore 逻辑层（可在 macOS 上 swift test）
├── Sources/CSCore/
│   ├── Models/                # SwiftData 实体
│   └── DesignSystem/          # 视觉 token 与组件（待建）
├── Tests/CSCoreTests/
├── docs/                      # 本目录
└── App/                       # Xcode App 工程（待建，Wave 5）
```

逻辑层与界面层分离的用意：`CSCore` 不依赖 UIKit/SwiftUI，可以在 macOS 上用 `swift test` 验证，不必每次都走模拟器。
