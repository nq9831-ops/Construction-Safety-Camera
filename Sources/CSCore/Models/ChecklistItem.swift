import Foundation
import SwiftData

/// 检查项常用词条：拍摄页「检查项」编辑卡的点选建议。
///
/// `isBuiltIn = true` 的词条来自 `BuiltInChecklist`（随版本内置、每次启动幂等补种，
/// 不允许删除）；`false` 是用户在拍摄页「存为常用」自己攒下的词条。
/// `categoryId` 对齐 `BuiltInCategory.rawValue` / `Capture.categoryId`，建议按当前栏目过滤。
@Model
public final class ChecklistItem {
    @Attribute(.unique) public var id: String
    public var name: String
    public var categoryId: String
    public var isBuiltIn: Bool
    /// 内置词条在栏目内的展示顺序（`BuiltInChecklist` 里的数组下标）；自定义词条不排序。
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        categoryId: String,
        isBuiltIn: Bool,
        sortOrder: Int = 0,
        createdAt: Date = Date.now
    ) {
        self.id = id
        self.name = name
        self.categoryId = categoryId
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
