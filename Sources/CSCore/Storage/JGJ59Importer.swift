import Foundation
import SwiftData

/// JGJ59-2011 十大分项模板的一键导入。
///
/// 落库形态：
/// - 十大分项 → `Category`，id = `jgj59_<key>`，sortOrder 从 `JGJ59Template.sortOrderBase`
///   （100）起，排在内置九栏之后；
/// - 各分项名下的分项检查评分表名 → `ChecklistItem`（`isBuiltIn = true`，
///   挂对应分项栏目 id），进检查项词库。
///
/// 幂等：按 id（分项栏目）与「categoryId+name+isBuiltIn」（词条）去重，
/// 重复导入不产生重复行；也不改写已存在行——用户改过的名不动。
public enum JGJ59Importer {

    /// 执行导入，返回本次实际新增的行数（栏目 + 词条）。
    @discardableResult
    public static func importTemplate(in context: ModelContext) -> Int {
        let existingCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let existingItems = (try? context.fetch(FetchDescriptor<ChecklistItem>())) ?? []
        var knownCategoryIds = Set(existingCategories.map(\.id))
        var knownItemKeys = Set(
            existingItems.filter(\.isBuiltIn).map { "\($0.categoryId)|\($0.name)" }
        )

        var inserted = 0
        for (index, section) in JGJ59Template.sections.enumerated() {
            let categoryId = JGJ59Template.categoryId(for: section)
            if !knownCategoryIds.contains(categoryId) {
                context.insert(
                    Category(
                        id: categoryId,
                        name: section.name,
                        sortOrder: JGJ59Template.sortOrderBase + index
                    )
                )
                knownCategoryIds.insert(categoryId)
                inserted += 1
            }
            for (itemIndex, name) in section.subSectionNames.enumerated() {
                let key = "\(categoryId)|\(name)"
                guard !knownItemKeys.contains(key) else { continue }
                knownItemKeys.insert(key)
                context.insert(
                    ChecklistItem(
                        name: name,
                        categoryId: categoryId,
                        isBuiltIn: true,
                        sortOrder: itemIndex
                    )
                )
                inserted += 1
            }
        }
        return inserted
    }
}
