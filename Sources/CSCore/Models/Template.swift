import Foundation
import SwiftData

/// 水印模板：某个栏目下的字段与布局预设。
///
/// 与竞品的模板库不同，模板不是让用户逐个挑选样式的，而是**栏目决定模板**：
/// 选定栏目 → 该栏目的默认模板生效 → 用户只填检查项。这是对「工具负累」的解法。
@Model
public final class Template {
    @Attribute(.unique) public var id: String
    public var name: String
    public var layoutJSON: String?
    public var isBuiltIn: Bool

    public var category: Category?

    @Relationship(deleteRule: .cascade, inverse: \WatermarkRule.template)
    public var rules: [WatermarkRule] = []

    public init(
        id: String = UUID().uuidString,
        name: String,
        layoutJSON: String? = nil,
        isBuiltIn: Bool = true,
        category: Category? = nil
    ) {
        self.id = id
        self.name = name
        self.layoutJSON = layoutJSON
        self.isBuiltIn = isBuiltIn
        self.category = category
    }
}
