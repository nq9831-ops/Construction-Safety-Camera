import CSCore
import Foundation

// MARK: - 台账行

/// 表格的一行：一条巡检记录 + 其媒体概览。
///
/// 数据源是库快照的 `CaptureDTO`（只读），工程/地点名优先用 id 关联的
/// 当前归档名，缺了就退回拍摄瞬间的快照名——两处都不空。
struct LedgerRow: Identifiable {
    let captureID: String
    let capturedAt: Date
    let categoryID: String
    let itemName: String
    let projectID: String?
    let projectName: String
    let siteID: String?
    let siteName: String
    let noteText: String
    let isArchived: Bool
    let isTrashed: Bool
    let photoCount: Int
    let videoCount: Int
    let photos: [PhotoDTO]
    /// 责任分包商名（快照扩展字段；包里没有该数据时为 nil，界面按「有则显」降级）。
    let subcontractorName: String?
    /// 关联的隐患单据（编号 + 状态 raw）。空数组 = 包里没有隐患数据或本记录无关联。
    let hazardRefs: [ExtendedSnapshot.HazardRef]

    var id: String { captureID }

    /// 栏目中文名（排序列用字符串）。
    var categoryName: String { MSCategory.name(for: categoryID) }

    /// 隐患列的展示文案：`安字第 261219-01 号 · 未整改`，多条用「；」连。
    /// 无关联隐患为 nil（表格显示「—」）。
    var hazardSummary: String? {
        guard !hazardRefs.isEmpty else { return nil }
        return hazardRefs
            .map { "\($0.number) · \(MSHazard.statusName($0.status))" }
            .joined(separator: "；")
    }

    /// 隐患列的排序键（无隐患排「—」语义：空串）。
    var hazardText: String { hazardSummary ?? "" }

    /// 分包商列的排序键。
    var subcontractorText: String { subcontractorName ?? "" }

    /// 归档状态的展示与语义：回收站 > 待归档 > 已归档。
    var archiveState: ArchiveState {
        if isTrashed { return .trashed }
        return isArchived ? .archived : .pending
    }

    /// 归档状态的数值序（表格排序列用）：已归档(0) < 待归档(1) < 回收站(2)。
    var archiveRank: Int { archiveState.rank }

    enum ArchiveState: String {
        case archived = "已归档"
        case pending = "待归档"
        case trashed = "回收站"

        var rank: Int {
            switch self {
            case .archived: 0
            case .pending: 1
            case .trashed: 2
            }
        }
    }

    /// 从快照构造（含工程/地点名的解析；扩展字段无数据时按「无」处理）。
    static func make(
        from capture: CaptureDTO,
        photos: [PhotoDTO],
        projectNames: [String: String],
        siteNames: [String: String],
        extended: ExtendedSnapshot
    ) -> LedgerRow {
        let related = photos.filter { $0.captureId == capture.id }
        let projectName = capture.projectId.flatMap { projectNames[$0] } ?? capture.projectNameSnapshot
        let siteName = capture.siteId.flatMap { siteNames[$0] } ?? capture.siteNameSnapshot
        let subcontractorID = extended.subcontractorByCapture[capture.id]
        return LedgerRow(
            captureID: capture.id,
            capturedAt: capture.capturedAt,
            categoryID: capture.categoryId,
            itemName: capture.itemName,
            projectID: capture.projectId,
            projectName: projectName.isEmpty ? "未命名工程" : projectName,
            siteID: capture.siteId,
            siteName: siteName.isEmpty ? "未选地点" : siteName,
            noteText: capture.note ?? "",
            isArchived: capture.isArchived,
            isTrashed: capture.deletedAt != nil,
            photoCount: related.filter { !$0.isVideo }.count,
            videoCount: related.filter { $0.isVideo }.count,
            photos: related,
            subcontractorName: subcontractorID.flatMap { extended.subcontractorNames[$0] },
            hazardRefs: extended.hazardsByCapture[capture.id] ?? []
        )
    }
}

// MARK: - 筛选条件

/// 台账的多条件筛选。全部条件同时满足（AND）；单条件为 nil 表示不过滤。
struct LedgerFilter: Equatable {
    /// 栏目 id；nil = 全部栏目。
    var categoryID: String?
    /// 工程 id；nil = 全部工程。
    var projectID: String?
    /// 日期范围（闭区间）；nil = 不限。
    var dateInterval: DateInterval?
    /// 关键词：匹配检查项 / 工程 / 地点 / 备注（不区分大小写）。
    var keyword: String = ""
    /// 是否包含回收站记录（默认不含）。
    var includeTrashed: Bool = false
    /// 是否只看隐患记录（周报口径同款）。
    var hazardOnly: Bool = false

    static let all = LedgerFilter()

    /// 是否处于「有筛选」状态（空态文案据此切换）。
    var isFiltering: Bool {
        self != LedgerFilter.all
    }
}

// MARK: - 查询

/// 台账查询：从库快照（`LibraryPayload`）筛选出表格行。
///
/// 纯函数、零 UI 依赖——快照本身只读，任何时候重复调用结果一致。
/// 排序不在这一层做：表格列头的点击排序（`sorted(using: sortOrder)`）在
/// 视图层完成，这里只给稳定的基础顺序（时间倒序）。
enum LedgerQuery {

    /// 查询行（已应用筛选；基础顺序 = 时间倒序，并列时按 id 兜底）。
    /// `extended` 是快照的扩展字段视图（分包商/隐患关联），缺省按无数据处理。
    static func rows(
        from payload: LibraryPayload,
        filter: LedgerFilter,
        extended: ExtendedSnapshot = ExtendedSnapshot()
    ) -> [LedgerRow] {
        let projectNames = nameMap(of: payload.projects, keyPath: \.id, valuePath: \.name)
        let siteNames = nameMap(of: payload.sites, keyPath: \.id, valuePath: \.name)
        let photosByCapture = Dictionary(grouping: payload.photos, by: { $0.captureId ?? "" })

        let keyword = filter.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var rows: [LedgerRow] = []
        for capture in payload.captures {
            // 回收站规则：默认不含；勾选「含回收站」才带回来。
            let trashed = capture.deletedAt != nil
            if trashed && !filter.includeTrashed { continue }

            if let categoryID = filter.categoryID, capture.categoryId != categoryID { continue }
            if let projectID = filter.projectID, capture.projectId != projectID { continue }
            if filter.hazardOnly, !MSCategory.isHazard(capture.categoryId) { continue }
            if let interval = filter.dateInterval, !interval.contains(capture.capturedAt) { continue }

            if !keyword.isEmpty {
                // 检查项 / 工程 / 地点 / 备注 四个字段拼接后子串匹配。
                // 用 U+001F 作分隔（正常输入不可能出现），避免跨字段误拼。
                let haystack = [
                    capture.itemName,
                    capture.projectNameSnapshot,
                    capture.siteNameSnapshot,
                    capture.note ?? "",
                ]
                .joined(separator: "\u{1F}")
                .lowercased()
                if !haystack.contains(keyword) { continue }
            }

            rows.append(.make(
                from: capture,
                photos: photosByCapture[capture.id] ?? [],
                projectNames: projectNames,
                siteNames: siteNames,
                extended: extended
            ))
        }

        // 基础顺序：时间倒序（并列按 id 兜底，保证结果稳定）。
        rows.sort { a, b in
            if a.capturedAt != b.capturedAt { return a.capturedAt > b.capturedAt }
            return a.captureID < b.captureID
        }
        return rows
    }

    /// 全部工程（按名称排序），工程树侧栏用。
    static func projects(from payload: LibraryPayload) -> [ProjectDTO] {
        payload.projects.sorted { $0.name < $1.name }
    }

    /// 工程下的地点数（工程树徽标）。
    static func siteCounts(from payload: LibraryPayload) -> [String: Int] {
        var counts: [String: Int] = [:]
        for site in payload.sites {
            guard let projectID = site.projectId else { continue }
            counts[projectID, default: 0] += 1
        }
        return counts
    }

    /// id → 名称映射。
    private static func nameMap<T>(
        of models: [T],
        keyPath: KeyPath<T, String>,
        valuePath: KeyPath<T, String>
    ) -> [String: String] {
        Dictionary(models.map { ($0[keyPath: keyPath], $0[keyPath: valuePath]) },
                   uniquingKeysWith: { first, _ in first })
    }
}
