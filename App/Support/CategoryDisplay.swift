import CSCore
import SwiftUI

/// 九栏目的展示信息：中文名、图标、强调色。
///
/// 中文名是**本地化表现**，不属于 CSCore——同一份 id 在数据库里始终是 `BuiltInCategory.rawValue`，
/// 这里只负责把它翻译给人看。水印烧录、台账分组、相机栏目条都从这里取名，三处不会漂移。
extension BuiltInCategory {
    var displayName: String {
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

    var symbolName: String {
        switch self {
        case .dailyPatrol: "checkmark.seal"
        case .hazard: "exclamationmark.triangle.fill"
        case .rectifyBefore: "arrow.uturn.left.circle"
        case .rectifyAfter: "checkmark.circle.fill"
        case .preShiftBriefing: "person.3.fill"
        case .specialEquipment: "gearshape.2.fill"
        case .edgeOpening: "square.dashed"
        case .fireHotWork: "flame.fill"
        case .civilizedConstruction: "leaf.fill"
        }
    }
}

enum CategoryDisplay {
    /// 九栏目，顺序即相机栏目条与图库 chips 的展示顺序。
    static let ordered: [BuiltInCategory] = BuiltInCategory.allCases

    /// id → 中文名。未知 id 原样返回，不编造分类。
    static func name(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.displayName ?? id
    }

    /// id → SF Symbol。
    static func symbol(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.symbolName ?? "camera.viewfinder"
    }

    /// 是否隐患记录（图库网格右上角的 ⚠ 标记）。
    static func isHazard(_ id: String) -> Bool {
        id == BuiltInCategory.hazard.rawValue
    }

    /// 默认栏目：首次启动时相机页选中「日常巡检」。
    static let `default` = BuiltInCategory.dailyPatrol
}
