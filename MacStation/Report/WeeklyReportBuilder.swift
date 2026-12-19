import CSCore
import Foundation

// MARK: - 周报聚合

/// 《安全工作周报》的数据聚合：统计卡 + 隐患明细。
///
/// 纯函数、零 UI——口径与台账一致：**不含回收站记录**、按拍摄时刻入区间。
/// 「隐患数」= 隐患记录栏目（`BuiltInCategory.hazard`）的记录数。
enum WeeklyReportBuilder {

    /// 聚合结果。
    struct WeeklyStats: Equatable {
        /// 区间内记录总数（不含回收站）。
        var totalRecords: Int
        /// 区间内隐患记录数。
        var hazardCount: Int
        /// 覆盖的栏目数（记录数 > 0 的栏目）。
        var coveredCategories: Int
        /// 九栏目分布（按栏目顺序，零记录的栏目也保留——报表要能看出缺口）。
        var categoryCounts: [CategoryCount]
        /// 隐患记录明细（时间升序）。
        var hazardRows: [HazardRow]
        /// 区间（报表抬头用）。
        var interval: DateInterval

        struct CategoryCount: Equatable {
            let categoryID: String
            let count: Int
        }

        struct HazardRow: Equatable {
            let capturedAt: Date
            let itemName: String
            let projectName: String
            let siteName: String
            let note: String?
        }
    }

    /// 从库快照聚合区间数据。
    static func aggregate(payload: LibraryPayload, interval: DateInterval) -> WeeklyStats {
        let projectNames = Dictionary(
            payload.projects.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let siteNames = Dictionary(
            payload.sites.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )

        // 区间内、非回收站的记录。
        let inRange = payload.captures.filter { capture in
            capture.deletedAt == nil && interval.contains(capture.capturedAt)
        }

        // 九栏目分布：全 9 个都给一行，零的栏目保留。
        let countsByCategory = Dictionary(
            inRange.map { ($0.categoryId, 1) },
            uniquingKeysWith: +
        )
        let categoryCounts = MSCategory.ordered.map { category in
            WeeklyStats.CategoryCount(
                categoryID: category.rawValue,
                count: countsByCategory[category.rawValue] ?? 0
            )
        }

        // 隐患明细（时间升序；同一时刻按检查项名兜底，保证稳定）。
        let hazardRows: [WeeklyStats.HazardRow] = inRange
            .filter { MSCategory.isHazard($0.categoryId) }
            .sorted {
                if $0.capturedAt != $1.capturedAt { return $0.capturedAt < $1.capturedAt }
                return $0.itemName < $1.itemName
            }
            .map { capture in
                let projectName = capture.projectId.flatMap { projectNames[$0] } ?? capture.projectNameSnapshot
                let siteName = capture.siteId.flatMap { siteNames[$0] } ?? capture.siteNameSnapshot
                return WeeklyStats.HazardRow(
                    capturedAt: capture.capturedAt,
                    itemName: capture.itemName,
                    projectName: projectName.isEmpty ? "未命名工程" : projectName,
                    siteName: siteName.isEmpty ? "未选地点" : siteName,
                    note: capture.note
                )
            }

        return WeeklyStats(
            totalRecords: inRange.count,
            hazardCount: hazardRows.count,
            coveredCategories: categoryCounts.filter { $0.count > 0 }.count,
            categoryCounts: categoryCounts,
            hazardRows: hazardRows,
            interval: interval
        )
    }
}
