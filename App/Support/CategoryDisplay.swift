import CSCore
import SwiftData
import SwiftUI

/// 内置栏目的展示信息：图标、强调色兜底。
///
/// 中文名的唯一权威在 `BuiltInCategory.defaultName`（CSCore 种子名）；这里只负责
/// 把它翻译给旧调用点。栏目可配置后（批次 A 起），**展示名以 Category 实体为准**——
/// 用户在设置页改过名的栏目，所有界面都要跟着显示新名。
extension BuiltInCategory {
    var displayName: String {
        defaultName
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

/// 栏目条的一个条目：从库内 `Category` 实体读出的展示单元。
///
/// 相机栏目条、图库分组/chips、移动/改栏目弹层都消费它——数据源统一，
/// 「设置页改名/增栏/排序」（批次 G 出管理界面）后三处不会漂移。
struct CategoryEntry: Identifiable, Equatable, Hashable {
    /// 数据库 id（即 `Category.id`）。
    let id: String
    /// 展示名（实体名，用户改过名即新名）。
    let name: String
    /// SF Symbol。内置九栏有专属图标；自定义栏目用通用相机图标。
    let symbolName: String
}

enum CategoryDisplay {
    /// 内置九栏目。**仅作 fallback 与语义锚点**：
    /// - 栏目条/筛选 chips 的真实顺序一律按 `Category` 实体的 `sortOrder` 读；
    /// - 只有库空（首启动种子前、异常态）时才退回这份顺序；
    /// - `hazard`/`rectify_before`/`rectify_after` 三个 id 的语义钉死在
    ///   `CSCore.CategoryCatalog.pinnedSemanticIds`，不可改名不可删。
    static let ordered: [BuiltInCategory] = BuiltInCategory.allCases

    /// 语义钉死的三个 id（守门 API 在 CSCore）。
    static let pinnedSemanticIds = CategoryCatalog.pinnedSemanticIds

    /// 按库内实体 `sortOrder` 读取栏目条。
    ///
    /// 实体为空时退回内置九栏（fallback 顺序），保证种子前的极端时刻界面仍可用。
    static func entries(in context: ModelContext) -> [CategoryEntry] {
        let fetched = (try? context.fetch(
            FetchDescriptor<CSCore.Category>(sortBy: [SortDescriptor(\.sortOrder)])
        )) ?? []
        return entries(from: fetched)
    }

    /// 实体列表 → 栏目条。库空时退回内置九栏。
    static func entries(from categories: [CSCore.Category]) -> [CategoryEntry] {
        guard !categories.isEmpty else {
            return ordered.map { category in
                CategoryEntry(id: category.rawValue, name: category.displayName,
                              symbolName: category.symbolName)
            }
        }
        return categories.map { category in
            CategoryEntry(
                id: category.id,
                name: category.name,
                symbolName: symbol(for: category.id)
            )
        }
    }

    /// id → 中文名（实体优先：用户改过名即新名；enum 兜底；未知 id 原样返回，不编造分类）。
    static func name(for id: String, in categories: [CSCore.Category]) -> String {
        if let entity = categories.first(where: { $0.id == id }) {
            return entity.name
        }
        return name(for: id)
    }

    /// id → 中文名（enum 兜底版）。给拿不到栏目列表的调用点（导出、验真等）用。
    static func name(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.displayName ?? id
    }

    /// id → SF Symbol。内置九栏有专属图标，其余（自定义栏目）用通用相机图标。
    static func symbol(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.symbolName ?? "camera.viewfinder"
    }

    /// 是否隐患记录（图库网格右上角的 ⚠ 标记）。语义钉死在 `hazard` id。
    static func isHazard(_ id: String) -> Bool {
        id == BuiltInCategory.hazard.rawValue
    }

    /// 默认栏目：首次启动时相机页选中「日常巡检」。
    static let `default` = BuiltInCategory.dailyPatrol
}
