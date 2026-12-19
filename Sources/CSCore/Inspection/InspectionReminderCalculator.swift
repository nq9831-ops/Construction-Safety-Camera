import Foundation

/// 频次驱动的巡查提醒判定（853号令第15条，批次C余项）。
///
/// 纯函数、不碰通知框架——给定检查项词库与全部记录，算出哪些检查项已经逾期；
/// 实际的本地通知调度交给 App 层（`ChecklistReminderScheduler`），和 `HazardReminderScheduler`
/// 的分工一致：这里只管判定，App 层只管排/撤通知。
public enum InspectionReminderCalculator {

    /// 一条逾期的排查提醒。
    public struct OverdueItem: Equatable, Sendable {
        public let checklistItemId: String
        public let name: String
        public let categoryId: String
        public let frequency: InspectionFrequency
        /// 最近一次匹配该检查项的拍摄时间；从未拍过该检查项则为 `nil`。
        public let lastInspectedAt: Date?

        public init(
            checklistItemId: String,
            name: String,
            categoryId: String,
            frequency: InspectionFrequency,
            lastInspectedAt: Date?
        ) {
            self.checklistItemId = checklistItemId
            self.name = name
            self.categoryId = categoryId
            self.frequency = frequency
            self.lastInspectedAt = lastInspectedAt
        }
    }

    /// 给定全部配置了频次的检查项与全部可见记录，算出哪些已经逾期
    /// （距上次排查超过频次对应的时间窗口）。
    ///
    /// 匹配规则：记录与检查项按「栏目 + 检查项名称（去空白）」配对——与
    /// `ChecklistSerializer` 的去重键同一套思路，不新引入 id 级别的强绑定
    /// （拍摄页的 `itemName` 是自由文本，用户选了词条建议后才等于词条名）。
    /// 回收站记录（`deletedAt != nil`）不计入「已排查」：软删除等于撤销了那次记录。
    public static func overdueItems(
        checklistItems: [ChecklistItem],
        captures: [Capture],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [OverdueItem] {
        var lastSeen: [String: Date] = [:]
        for capture in captures where capture.deletedAt == nil {
            let key = matchKey(categoryId: capture.categoryId, name: capture.itemName)
            if let existing = lastSeen[key], existing >= capture.capturedAt {
                continue
            }
            lastSeen[key] = capture.capturedAt
        }

        var overdue: [OverdueItem] = []
        for item in checklistItems {
            guard let frequency = item.frequency else { continue }
            let key = matchKey(categoryId: item.categoryId, name: item.name)
            let lastInspectedAt = lastSeen[key]

            let isOverdue: Bool
            if let lastInspectedAt {
                let elapsedDays = calendar.dateComponents([.day], from: lastInspectedAt, to: now).day ?? 0
                isOverdue = elapsedDays >= frequency.intervalDays
            } else {
                // 从未排查过：只要配置了频次就视为逾期——没有宽限期，
                // 新配的排查清单项当天就该查，不等「用满一个周期」才提醒。
                isOverdue = true
            }
            guard isOverdue else { continue }

            overdue.append(
                OverdueItem(
                    checklistItemId: item.id,
                    name: item.name,
                    categoryId: item.categoryId,
                    frequency: frequency,
                    lastInspectedAt: lastInspectedAt
                )
            )
        }
        return overdue
    }

    private static func matchKey(categoryId: String, name: String) -> String {
        "\(categoryId)|\(name.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
