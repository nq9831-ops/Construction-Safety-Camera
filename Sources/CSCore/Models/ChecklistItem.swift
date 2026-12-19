import Foundation
import SwiftData

/// 检查项常用词条：拍摄页「检查项」编辑卡的点选建议，同时也是排查清单条目
/// （853号令第15条要求：排查范围、排查内容、排查方法、排查频次）。
///
/// `isBuiltIn = true` 的词条来自 `BuiltInChecklist`（随版本内置、每次启动幂等补种，
/// 不允许删除）；`false` 是用户在拍摄页「存为常用」自己摞下的词条。
/// `categoryId` 对齐 `BuiltInCategory.rawValue` / `Capture.categoryId`，建议按当前栏目过滤。
///
/// 排查清单四要素（`scope`/`content`/`method`/`frequency`）均为可选：旧词条、用户自定义
/// 词条可以不配置，拍摄页只在配置了的字段上显示只读说明行；`frequency` 额外驱动巡查提醒
/// （见 `InspectionReminderCalculator`）。
@Model
public final class ChecklistItem {
    @Attribute(.unique) public var id: String
    public var name: String
    public var categoryId: String
    public var isBuiltIn: Bool
    /// 内置词条在栏目内的展示顺序（`BuiltInChecklist` 里的数组下标）；自定义词条不排序。
    public var sortOrder: Int
    public var createdAt: Date

    /// 排查范围：该检查项覆盖的部位/设施（如「基坑周边地表、支护结构顶部」）。
    public var scope: String?
    /// 排查内容：具体要看什么（如「地表裂缝、支护变形、积水」）。
    public var content: String?
    /// 排查方法：怎么查（如「目视 + 测斜仪监测数据比对」）。
    public var method: String?
    /// 排查频次（存 raw，经 `frequency` 解包）。`nil` = 未配置频次，不参与巡查提醒。
    public var frequencyRaw: String?

    /// 排查频次（经 `frequencyRaw` 解包）。
    public var frequency: InspectionFrequency? {
        get { frequencyRaw.flatMap(InspectionFrequency.init(rawValue:)) }
        set { frequencyRaw = newValue?.rawValue }
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        categoryId: String,
        isBuiltIn: Bool,
        sortOrder: Int = 0,
        createdAt: Date = Date.now,
        scope: String? = nil,
        content: String? = nil,
        method: String? = nil,
        frequency: InspectionFrequency? = nil
    ) {
        self.id = id
        self.name = name
        self.categoryId = categoryId
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.scope = scope
        self.content = content
        self.method = method
        self.frequencyRaw = frequency?.rawValue
    }
}

/// 排查频次。驱动巡查提醒的时间窗口——与 `InspectionReminderCalculator` 配套。
public enum InspectionFrequency: String, CaseIterable, Sendable {
    /// 每班次（班前）。
    case perShift = "per_shift"
    case daily
    case weekly
    case monthly

    public var displayName: String {
        switch self {
        case .perShift: "每班次"
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        }
    }

    /// 到期判定窗口（天）：距上次排查超过这个天数即视为该提醒巡查。
    /// `perShift` 与 `daily` 口径一致——班前检查按「日」为最小粒度判断，
    /// 不在应用层区分「早班/晚班」。
    public var intervalDays: Int {
        switch self {
        case .perShift, .daily: 1
        case .weekly: 7
        case .monthly: 30
        }
    }
}
