import Foundation

/// JGJ59-2011《建筑施工安全检查标准》内置模板数据。
///
/// 汇总表十大分项 + 分值（合计 100 分），附 19 张分项检查评分表名。
/// **19 分项名的逐表编号（B.1~B.19）与公开副本不一致，待标准 PDF 原件核对**
/// （迭代总案 §2.3/§7）——名称先按通行副本给出，核对后只改这里一处。
/// 每个分项下的**检查评分条目本批先空**（批次 D 出标准化评分表时补齐）。
///
/// 导入落库：十大分项 → `Category`（id 前缀 `jgj59_`，sortOrder 从 100 起，
/// 排在内置九栏之后）；分项表名 → `ChecklistItem`（isBuiltIn，挂对应分项栏目）。
/// 导入函数见 `JGJ59Importer`（幂等：重复导入不产生重复行）。
public enum JGJ59Template {

    /// 一个分项：分项名、满分、名下的分项检查评分表名。
    public struct Section: Sendable {
        public let id: String
        public let name: String
        /// 汇总表满分。
        public let maxScore: Int
        /// 名下的分项检查评分表名（检查评分条目本批先空）。
        public let subSectionNames: [String]

        public init(id: String, name: String, maxScore: Int, subSectionNames: [String]) {
            self.id = id
            self.name = name
            self.maxScore = maxScore
            self.subSectionNames = subSectionNames
        }
    }

    /// 数据库内 JGJ59 栏目 id 的统一前缀。
    public static let idPrefix = "jgj59_"

    /// 分项栏目落库后的 sortOrder 起点（避开内置九栏 0…8 与用户自定义的常用区间）。
    public static let sortOrderBase = 100

    /// 十大分项（满分合计 100）。
    public static let sections: [Section] = [
        Section(id: "safety_management", name: "安全管理", maxScore: 10, subSectionNames: [
            "安全管理检查评分表",
        ]),
        Section(id: "civilized_construction", name: "文明施工", maxScore: 15, subSectionNames: [
            "文明施工检查评分表",
        ]),
        Section(id: "scaffolding", name: "脚手架", maxScore: 10, subSectionNames: [
            "扣件式钢管脚手架检查评分表",
            "门式钢管脚手架检查评分表",
            "碗扣式钢管脚手架检查评分表",
            "满堂脚手架检查评分表",
            "附着式升降脚手架检查评分表",
            "悬挑式脚手架检查评分表",
        ]),
        Section(id: "foundation_pit", name: "基坑", maxScore: 10, subSectionNames: [
            "基坑支护检查评分表",
            "基坑降排水检查评分表",
        ]),
        Section(id: "formwork_support", name: "模板支架", maxScore: 10, subSectionNames: [
            "模板支架检查评分表",
        ]),
        Section(id: "work_at_height", name: "高处作业", maxScore: 10, subSectionNames: [
            "高处作业检查评分表",
            "操作平台检查评分表",
        ]),
        Section(id: "construction_electricity", name: "施工用电", maxScore: 10, subSectionNames: [
            "施工用电检查评分表",
        ]),
        Section(id: "material_hoist_and_hoist", name: "物料提升与施工升降机", maxScore: 10, subSectionNames: [
            "物料提升机检查评分表",
            "施工升降机检查评分表",
        ]),
        Section(id: "tower_crane_and_lifting", name: "塔吊与起重吊装", maxScore: 10, subSectionNames: [
            "塔式起重机检查评分表",
            "起重吊装检查评分表",
        ]),
        Section(id: "construction_tools", name: "施工机具", maxScore: 5, subSectionNames: [
            "施工机具检查评分表",
        ]),
    ]

    /// 满分合计（校验 100）。
    public static var totalScore: Int {
        sections.reduce(0) { $0 + $1.maxScore }
    }

    /// 分项表名总数（校验 19）。
    public static var subSectionCount: Int {
        sections.reduce(0) { $0 + $1.subSectionNames.count }
    }

    /// 分项栏目落库 id（`jgj59_` + 分项 key）。
    public static func categoryId(for section: Section) -> String {
        idPrefix + section.id
    }
}
