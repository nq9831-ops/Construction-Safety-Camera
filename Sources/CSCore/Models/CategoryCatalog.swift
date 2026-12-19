import Foundation
import SwiftData

/// 栏目体系的目录级常量与保护 API。
///
/// 批次 A 起栏目从「只读内置九栏」升级为「可配置」（增行/改名/排序，批次 G 出
/// 管理界面），但有几条 id 是全系统的语义锚点，绝不能被配置改坏：
/// - 内置九栏目 id **不可删除**（删除等于把按栏目归档的历史照片变成孤儿）；
/// - `hazard` / `rectify_before` / `rectify_after` 三个 id 连**改名**都不行——
///   隐患闭环（批次 B）的发起与配对、词库与统计都钉死在这三个语义上；
///   展示名想改可以，数据库 id 语义不动。
public enum CategoryCatalog {

    /// 语义钉死的三个 id：不可改名、不可删除。
    public static let pinnedSemanticIds: Set<String> = [
        BuiltInCategory.hazard.rawValue,
        BuiltInCategory.rectifyBefore.rawValue,
        BuiltInCategory.rectifyAfter.rawValue,
    ]

    /// 内置九栏目 id（enum 顺序即补种时的默认排序）。
    public static let builtInIds: [String] = BuiltInCategory.allCases.map(\.rawValue)

    /// 守门：能否删除该栏目。内置九栏一律不可删；自定义栏目可删。
    public static func canDelete(_ id: String) -> Bool {
        !builtInIds.contains(id)
    }

    /// 守门：能否改名。钉死三项之外都可改名（含其余内置六栏）。
    public static func canRename(_ id: String) -> Bool {
        !pinnedSemanticIds.contains(id)
    }

    /// 幂等补种内置九栏目。**只补缺，不碰存量**：
    /// 已存在的 id 一律不改 name / sortOrder（用户改过的名、调过的序不能被
    /// 每次启动重置回去）。返回本次实际插入的条数。
    @discardableResult
    public static func seedBuiltIns(in context: ModelContext) -> Int {
        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let knownIds = Set(existing.map(\.id))
        var inserted = 0
        for (index, category) in BuiltInCategory.allCases.enumerated() {
            guard !knownIds.contains(category.rawValue) else { continue }
            context.insert(
                Category(id: category.rawValue, name: category.defaultName, sortOrder: index)
            )
            inserted += 1
        }
        return inserted
    }
}
