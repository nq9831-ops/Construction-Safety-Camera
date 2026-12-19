import Foundation
import SwiftData

/// 九栏目之一。归类是拍摄动作的一部分：快门之前选定，随照片一起落库。
@Model
public final class Category {
    @Attribute(.unique) public var id: String
    public var name: String
    public var sortOrder: Int

    @Relationship(deleteRule: .cascade, inverse: \Template.category)
    public var templates: [Template] = []

    public init(
        id: String = UUID().uuidString,
        name: String,
        sortOrder: Int
    ) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }
}

public enum BuiltInCategory: String, CaseIterable, Sendable {
    case dailyPatrol = "daily_patrol"
    case hazard = "hazard"
    case rectifyBefore = "rectify_before"
    case rectifyAfter = "rectify_after"
    case preShiftBriefing = "pre_shift_briefing"
    case specialEquipment = "special_equipment"
    case edgeOpening = "edge_opening"
    case fireHotWork = "fire_hot_work"
    case civilizedConstruction = "civilized_construction"
}

public extension BuiltInCategory {
    /// 内置栏目的默认中文名。是**种子名**（`CategoryCatalog.seedBuiltIns` 落库用），
    /// 不是展示名的唯一来源：栏目可配置后，展示名以 Category 实体为准（App 层
    /// `CategoryDisplay` 读取），这里只兜底首次落库与「库空时退回」两种场景。
    var defaultName: String {
        switch self {
        case .dailyPatrol: "日常巡检"
        case .hazard: "隐患记录"
        case .rectifyBefore: "整改前"
        case .rectifyAfter: "整改后"
        case .preShiftBriefing: "班前教育"
        case .specialEquipment: "特种设备"
        case .edgeOpening: "临边洞口"
        case .fireHotWork: "消防动火"
        case .civilizedConstruction: "文明施工"
        }
    }
}
