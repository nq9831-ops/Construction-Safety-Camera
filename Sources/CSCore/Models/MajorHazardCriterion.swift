import Foundation
import SwiftData

/// 重大事故隐患判定表的一条判定条目（853号令第17条，批次C余项）。
///
/// 法规原文（用户所说的「建质规〔2024〕5号」）在当前环境下无法核实到可信来源，
/// 所以目录**不内置任何条目**——从空列表开始，由用户在维护页按真实依据逐条添加。
/// `sourceNote` 默认写「待核对」，提醒这一条还没有对过原文；用户确认出处后可以
/// 把它改成具体条款号，界面上不再提示。
///
/// 用法见 `Hazard.majorCriteriaChecked`：判定重大隐患时勾选命中的条目，只做
/// 「建议按重大隐患管理」的提示，最终是否判定仍由人工点击确认——程序不自动定性。
@Model
public final class MajorHazardCriterion {
    @Attribute(.unique) public var id: String
    /// 条目描述（用户填写的判定依据文字）。
    public var text: String
    /// 出处说明。默认「待核对」；用户核实后可改写为具体条款号。
    public var sourceNote: String
    /// 列表展示顺序（用户可调整；新增条目追加在末尾）。
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        text: String,
        sourceNote: String = "待核对",
        sortOrder: Int = 0,
        createdAt: Date = .now
    ) {
        self.id = id
        self.text = text
        self.sourceNote = sourceNote
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
