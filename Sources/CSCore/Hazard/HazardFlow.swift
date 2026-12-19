import Foundation
import SwiftData

/// 隐患发起（批次 B 第一步）的领域操作：拍摄确认页保存时创建 `Hazard` 单据，
/// 把本次 Capture 挂**整改前**关系、写责任分包商。
///
/// 全部落库动作集中在此，App 层不再散着拼字段——编号生成、默认时限、
/// 关系挂接的口径全库只有一份，`swift test` 直接覆盖。
public enum HazardFlow {

    public enum FlowError: Error, Equatable {
        /// 工程不存在（capture.projectId 指不到库内 Project）。
        case projectNotFound
    }

    /// 默认整改时限：3 天（roadmap 批次 B：「时限默认 3 天可改」）。
    public static let defaultDeadlineDays = 3

    /// 默认时限：签发日起第 N 天的**当日末尾**（23:59:59）。「限于 ×年×月×日前」
    /// 含当日整日有效——与 `HazardStateMachine.isOverdue` 的边界口径一致：
    /// 时限点上不算超期，过点（次日 0 点起）才判超。
    public static func defaultDeadline(from now: Date, days: Int = defaultDeadlineDays, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: now)
        let windowEnd = calendar.date(byAdding: .day, value: max(1, days), to: dayStart) ?? now
        return windowEnd.addingTimeInterval(-1)
    }

    /// 发起一条隐患。
    ///
    /// - Parameters:
    ///   - capture: 本次拍摄的记录（`hazard` 或 `rectify_before` 栏目）。
    ///     调用方须已把记录 insert 进 `context`（确认页入库流程先 Capture 后 Hazard）。
    ///   - subcontractor: 责任分包商。nil = 未指派（总包自查等）。
    ///   - content: 隐患内容正文。nil 时退用 `capture.itemName`（检查项）。
    ///   - deadline: 整改时限。调用方给 nil 就真的不限期（如实，不代编）。
    ///   - issuedBy: 签发人（当前拍摄人）。
    ///   - now: 编号签发时刻（测试传固定值可复现）。
    ///   - calendar: 编号日期令牌与时限换算用的历法。
    ///   - context: 主线程 ModelContext。调用方负责 save。
    @discardableResult
    public static func issue(
        for capture: Capture,
        subcontractor: Subcontractor?,
        content: String? = nil,
        location: String? = nil,
        rectificationAdvice: String? = nil,
        deadline: Date?,
        issuedBy: String?,
        now: Date = .now,
        calendar: Calendar = .current,
        in context: ModelContext
    ) throws -> Hazard {
        // 工程解析：编号前缀挂在 Project 上，指不到就如实报错（不落无主单据）。
        var project: Project?
        if let projectId = capture.projectId {
            var descriptor = FetchDescriptor<Project>(predicate: #Predicate { $0.id == projectId })
            descriptor.fetchLimit = 1
            project = (try? context.fetch(descriptor))?.first
        }
        guard project != nil || capture.projectId == nil else {
            throw FlowError.projectNotFound
        }

        // 编号：库里已有编号全量给生成器按当日过滤（跨前缀防撞号见生成器实现）。
        let existing = (try? context.fetch(FetchDescriptor<Hazard>()))?.map(\.number) ?? []
        let prefix = project?.noticePrefix ?? "安字第"
        let number = HazardNumberGenerator.next(
            existing: existing,
            date: now,
            prefix: prefix,
            calendar: calendar
        )

        let trimmedContent: String
        if let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            trimmedContent = capture.itemName
        }

        let hazard = Hazard(
            projectId: capture.projectId,
            number: number,
            subcontractor: subcontractor,
            content: trimmedContent,
            location: location,
            rectificationAdvice: rectificationAdvice,
            deadline: deadline,
            issuedBy: issuedBy,
            status: .open,
            noticeNumber: number,
            createdAt: now
        )
        context.insert(hazard)

        // 证据挂接：本次 Capture 挂整改前关系；责任分包商写进 Capture 的索引字段
        // （批次 A 已备好的 provenance/subcontractorID 通道）。
        capture.hazardBefore = hazard
        capture.subcontractorID = subcontractor?.id

        return hazard
    }
}

/// 复查配对（批次 B 第四步）：整改后照片与隐患单据的自动建议口径。
///
/// roadmap 配对口径：**时间序 + 同检查项 + 同分包**。纯函数、可穷举测试——
/// App 层的「整改后照片挂接」页与将来的自动配对共用同一实现。
public enum HazardPairing {

    /// 配对得分：时间序是门槛，同检查项/同分包各 +1。
    private struct Suggestion {
        let capture: Capture
        let score: Int
        /// 检查项/分包两条主判据各中了哪条（UI 展示用）。
        let matchedItem: Bool
        let matchedSubcontractor: Bool
    }

    /// 给出整改后照片的自动建议（按分排序；同分按拍摄时间与签发时间更近者靠前）。
    ///
    /// 门槛与过滤：
    /// - 在隐患**签发之后**拍摄（时间序；同一时刻含在内）；
    /// - 未进回收站（`deletedAt == nil`）；
    /// - 尚未挂到其他隐患的整改后关系上（`hazardAfter == nil` 或已是本单）；
    /// - 至少命中「同检查项」「同分包」其一才进建议（纯时间序噪音太大）。
    ///
    /// 同检查项 = `Capture.itemName` 与隐患内容正文（去空白）一致；
    /// 同分包 = `Capture.subcontractorID` 与隐患责任分包商 id 一致（双方都未指派也算一致）。
    public static func suggestAfterCaptures(
        for hazard: Hazard,
        candidates: [Capture],
        calendar: Calendar = .current
    ) -> [Capture] {
        let suggestions = scoredSuggestions(for: hazard, candidates: candidates)
        return suggestions.map(\.capture)
    }

    /// 深链补拍后能否自动挂接（`hazard.afterCaptures`）。
    ///
    /// 判定：不在回收站、栏目为「整改后」、拍摄不早于隐患签发、尚未挂到任何隐患。
    /// 已挂到本单也返回 false——调用方的赋值是幂等的，不需要重复执行。
    public static func canAutoAttach(capture: Capture, to hazard: Hazard) -> Bool {
        if capture.deletedAt != nil { return false }
        guard capture.categoryId == BuiltInCategory.rectifyAfter.rawValue else { return false }
        if capture.capturedAt < hazard.createdAt { return false }
        if capture.hazardAfter != nil { return false }
        return true
    }

    /// 带得分与命中标记的建议（App 层展示「为什么推荐它」用）。
    public static func scoredSuggestions(
        for hazard: Hazard,
        candidates: [Capture]
    ) -> [(capture: Capture, matchedItem: Bool, matchedSubcontractor: Bool)] {
        let hazardContent = hazard.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let hazardSubcontractorId = hazard.subcontractor?.id

        var suggestions: [Suggestion] = []
        for candidate in candidates {
            // 时间序门槛：签发之后拍的才算整改后证据。
            if candidate.capturedAt < hazard.createdAt { continue }
            // 回收站里的不算；已挂其他隐患整改后关系的不抢。
            if candidate.deletedAt != nil { continue }
            if let attached = candidate.hazardAfter, attached.id != hazard.id { continue }

            let matchedItem = !hazardContent.isEmpty
                && candidate.itemName.trimmingCharacters(in: .whitespacesAndNewlines) == hazardContent
            let matchedSubcontractor = candidate.subcontractorID == hazardSubcontractorId
            guard matchedItem || matchedSubcontractor else { continue }

            suggestions.append(
                Suggestion(
                    capture: candidate,
                    score: (matchedItem ? 1 : 0) + (matchedSubcontractor ? 1 : 0),
                    matchedItem: matchedItem,
                    matchedSubcontractor: matchedSubcontractor
                )
            )
        }

        // 排序：得分高在前；同分按「离签发越近越像同一次整改」。
        suggestions.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lhsGap = abs(lhs.capture.capturedAt.timeIntervalSince(hazard.createdAt))
            let rhsGap = abs(rhs.capture.capturedAt.timeIntervalSince(hazard.createdAt))
            if lhsGap != rhsGap { return lhsGap < rhsGap }
            return lhs.capture.capturedAt > rhs.capture.capturedAt
        }
        return suggestions.map { ($0.capture, $0.matchedItem, $0.matchedSubcontractor) }
    }
}
