import Foundation
import SwiftData

/// 把 `BuiltInChecklist` 幂等补种进数据库：每次启动都可安全调用，绝不重复。
///
/// 去重键是「`categoryId` + `name` + `isBuiltIn`」三元组——同名自定义词条
/// 不挡内置词条补种，内置词条也不会顶掉用户自定义的同名词条。
/// 放在 CSCore（而不是 App 层）是为了让 `swift test` 无需 UI 就能验证幂等性。
public enum ChecklistSeeder {

    /// 补种全部内置词条，返回本次实际插入的条数（已存在的不插）。
    @discardableResult
    public static func seed(in context: ModelContext) -> Int {
        let existing = (try? context.fetch(FetchDescriptor<ChecklistItem>())) ?? []
        var known = Set(
            existing.filter(\.isBuiltIn).map { "\($0.categoryId)|\($0.name)" }
        )
        var inserted = 0
        for group in BuiltInChecklist.items {
            for (index, name) in group.names.enumerated() {
                let key = "\(group.categoryId)|\(name)"
                guard !known.contains(key) else { continue }
                known.insert(key)
                context.insert(
                    ChecklistItem(
                        name: name,
                        categoryId: group.categoryId,
                        isBuiltIn: true,
                        sortOrder: index
                    )
                )
                inserted += 1
            }
        }
        return inserted
    }
}
