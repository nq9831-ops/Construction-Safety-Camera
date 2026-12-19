import Foundation

/// 180日内同一单元3次以上同类重大隐患的倒查统计（853号令第17/18条，批次C余项）。
///
/// 口径（已与用户确认）：
/// - 「同一单元」= 责任单位，即 `Hazard.subcontractor`；未指派分包商的隐患归入
///   「项目部自查」桶（用哨兵 id 表示，不是真实的 `Subcontractor`）。
/// - 「同类」= 整改前照片对应的检查项（栏目 + 检查项名）；没有整改前照片的，
///   退回按隐患正文（去空白）分类。
/// - 看的是「曾判定为重大」（`Hazard.wasEverMajor`），不是当前状态——已关闭的
///   历史记录必须仍然算数，这正是新增 `wasEverMajor` 持久标记的原因。
public enum MajorHazardLookback {

    /// 责任单位标识：分包商 id，或「项目部自查」哨兵值（无指派分包商时）。
    public static let projectSelfCheckUnitId = "__project_self_check__"
    public static let projectSelfCheckUnitLabel = "项目部自查"

    /// 一次「倒查命中」：同一单元 + 同类，在180日窗口内出现 ≥ 阈值次曾判定为重大的隐患。
    public struct Hit: Equatable, Sendable {
        public let unitId: String
        public let unitLabel: String
        /// 分类键（内部用，不直接展示）：栏目id+检查项名，或 `content:<正文>`。
        public let category: String
        /// 命中窗口内的隐患单 id，按签发时间升序。
        public let hazardIds: [String]

        public var count: Int { hazardIds.count }

        public init(unitId: String, unitLabel: String, category: String, hazardIds: [String]) {
            self.unitId = unitId
            self.unitLabel = unitLabel
            self.category = category
            self.hazardIds = hazardIds
        }
    }

    /// 给定全部隐患单（含已关闭的），找出命中倒查阈值的 (责任单位, 同类) 组合。
    ///
    /// - Parameters:
    ///   - hazards: 全部隐患单；函数内部只看 `wasEverMajor == true` 的。
    ///   - windowDays: 倒查窗口，853号令规定 180 天。
    ///   - threshold: 命中阈值，853号令规定 3 次。
    ///   - calendar: 日期换算用的历法，测试传固定值保证可复现。
    public static func lookbackHits(
        hazards: [Hazard],
        windowDays: Int = 180,
        threshold: Int = 3,
        calendar: Calendar = .current
    ) -> [Hit] {
        let majors = hazards.filter(\.wasEverMajor)
        guard majors.count >= threshold else { return [] }

        struct Entry {
            let hazardId: String
            let unitId: String
            let unitLabel: String
            let category: String
            let issuedAt: Date
        }

        let entries: [Entry] = majors.map { hazard in
            Entry(
                hazardId: hazard.id,
                unitId: hazard.subcontractor?.id ?? projectSelfCheckUnitId,
                unitLabel: hazard.subcontractor?.name ?? projectSelfCheckUnitLabel,
                category: lookbackCategory(for: hazard),
                issuedAt: hazard.createdAt
            )
        }

        let grouped = Dictionary(grouping: entries) { "\($0.unitId)\u{1}\($0.category)" }

        var hits: [Hit] = []
        for group in grouped.values {
            guard group.count >= threshold else { continue }
            let sorted = group.sorted { $0.issuedAt < $1.issuedAt }

            // 滑动窗口：排过序后，「任意N条落在W天内」等价于「存在一组连续N条，
            // 首尾时间差 ≤ W天」——连续分组已经是跨度最小的候选，不用枚举所有子集。
            var hitRange: Range<Int>?
            for end in (threshold - 1)..<sorted.count {
                let start = end - threshold + 1
                let days = calendar.dateComponents(
                    [.day], from: sorted[start].issuedAt, to: sorted[end].issuedAt
                ).day ?? Int.max
                if days <= windowDays {
                    hitRange = start..<(end + 1)
                    break
                }
            }
            guard let hitRange else { continue }

            let first = sorted[hitRange.lowerBound]
            hits.append(
                Hit(
                    unitId: first.unitId,
                    unitLabel: first.unitLabel,
                    category: first.category,
                    hazardIds: sorted[hitRange].map(\.hazardId)
                )
            )
        }
        return hits.sorted { ($0.unitLabel, $0.category) < ($1.unitLabel, $1.category) }
    }

    /// 「同类」判定：整改前照片对应的检查项（栏目+检查项名）；没有整改前照片退回隐患正文。
    ///
    /// `beforeCaptures` 取首张——隐患单发起时（`HazardFlow.issue`）只挂一张整改前照片，
    /// 实践中不会有第二张；万一将来有多张，这里的取法需要跟着调整判定依据。
    private static func lookbackCategory(for hazard: Hazard) -> String {
        if let beforePhoto = hazard.beforeCaptures.first {
            let item = beforePhoto.itemName.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(beforePhoto.categoryId)\u{1}\(item)"
        }
        return "content:\(hazard.content.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
