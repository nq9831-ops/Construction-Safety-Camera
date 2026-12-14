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
